import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Builds synthetic evidence. Merchants are invented or well-known public brands; every
/// address is synthetic.
enum Fixture {
    static let asOf = day("2026-12-01")

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func day(_ iso: String) -> Date { BillingDay(isoDate: iso)!.startOfDay(in: calendar) }

    static func iso(_ date: Date) -> String { BillingDay(date, calendar: calendar).isoDate }

    static func shift(_ iso: String, months: Int = 0, days: Int = 0) -> String {
        let moved = calendar.date(byAdding: .month, value: months, to: day(iso))!
        return Self.iso(calendar.date(byAdding: .day, value: days, to: moved)!)
    }

    static func mail(
        _ id: String, _ date: String, _ kind: MailEvidence.Kind = .charge, from sender: String, name: String? = nil,
        product: String? = nil, amount: String? = nil, currency: String = "EUR", cycle: BillingCycle? = nil,
        next: String? = nil, access: String? = nil, reference: String? = nil, subscription: String? = nil,
        certainty: MailEvidence.Certainty = .stated, method: String? = nil, excerpt: String = ""
    ) -> MailEvidence {
        MailEvidence(messageID: id, date: day(date), channel: MerchantResolver.channel(forSender: sender),
                     merchant: MerchantResolver.identity(named: name, sender: sender), product: product, kind: kind,
                     certainty: certainty, amount: amount.flatMap { Decimal(string: $0) },
                     currency: amount == nil ? nil : currency, statedCycle: cycle, nextChargeDate: next.map(day),
                     accessEnds: access.map(day), reference: reference, subscriptionReference: subscription,
                     paymentMethod: method, excerpt: excerpt, subject: "Synthetic message", sender: sender,
                     sourceURL: URL(string: "https://example.org/message/" + id))
    }

    /// Charges every `months` calendar months (or `days` days) from `start`.
    static func series(
        _ prefix: String, from start: String, count: Int, months: Int = 1, days: Int = 0, sender: String,
        name: String? = nil, product: String? = nil, amount: String? = "9.99", amounts: [String]? = nil,
        currency: String = "EUR", cycle: BillingCycle? = nil
    ) -> [MailEvidence] {
        (0..<count).map { index in
            let date = days > 0 ? shift(start, days: days * index) : shift(start, months: months * index)
            return mail("\(prefix)-\(index)", date, from: sender, name: name, product: product,
                        amount: amounts?[index] ?? amount, currency: currency, cycle: cycle)
        }
    }
}

struct SubscriptionLedgerTests {
    private let asOf = Fixture.asOf
    private let streamly = "Streamly <billing@streamly.example>"
    private let paypal = "PayPal <service@paypal.it>"

    private func build(_ evidence: [MailEvidence], asOf: Date? = nil) -> LedgerResult {
        SubscriptionLedger.build(from: evidence, asOf: asOf ?? self.asOf)
    }

    // 1
    @Test func equalMonthlyChargesAreConfirmed() throws {
        let result = build(Fixture.series("s", from: "2026-07-15", count: 5, sender: streamly))
        let candidate = try #require(result.candidates.first)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        #expect(candidate.status == .active && candidate.confidence == .confirmed)
        #expect(candidate.cycle == .monthly && candidate.price == Decimal(string: "9.99") && candidate.currency == "EUR")
        #expect(candidate.nextCharge == Fixture.day("2026-12-15"))
        #expect(candidate.lastCharge == Fixture.day("2026-11-15"))
        #expect(candidate.merchant.name == "Streamly")
        #expect(candidate.basis == "Five monthly payments of 9.99 EUR, the last on 15 Nov 2026.")
        #expect(candidate.evidence.map(\.messageID) == ["s-4", "s-3", "s-2", "s-1", "s-0"])
        #expect(!candidate.priceVaries && candidate.priceTimeline.count == 1)
    }

    // 2
    @Test func yearlyPriceChangeStaysOneCandidate() throws {
        let sender = "Vault Notes <billing@vaultnotes.example>"
        let evidence = [Fixture.mail("y1", "2024-12-10", from: sender, amount: "17.07"),
                        Fixture.mail("y2", "2025-12-10", from: sender, amount: "18.29")]
        let result = build(evidence)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.cycle == .yearly && candidate.price == Decimal(string: "18.29"))
        #expect(candidate.priceTimeline.map(\.price) == [Decimal(string: "17.07")!, Decimal(string: "18.29")!])
        #expect(candidate.priceTimeline.map(\.effectiveFrom.isoDate) == ["2024-12-10", "2025-12-10"])
        #expect(!candidate.priceVaries)
        #expect(candidate.nextCharge == Fixture.day("2026-12-10"))
    }

    // 3
    @Test func authorizationThenIrregularChargesIsUsage() {
        var evidence = [Fixture.mail("auth", "2026-01-04", .authorization, from: paypal, name: "Uber Payments BV")]
        var date = "2026-01-06"
        for index in 0..<36 {
            let amount = String(format: "%.2f", 6.4 + Double((index * 37) % 23) * 1.13)
            let name = index.isMultiple(of: 3) ? "Uber BV" : "Uber Payments BV"
            evidence.append(Fixture.mail("ride-\(index)", date, from: paypal, name: name, amount: amount))
            date = Fixture.shift(date, days: 2 + (index * 5) % 13)
        }
        let result = build(evidence)
        #expect(result.candidates.isEmpty)
        #expect(result.dismissed.map(\.reason) == [.usage])
        #expect(result.dismissed.first?.evidence.count == 37)
    }

    // 4
    @Test func authorizationAloneOrWithOneChargeIsDismissed() {
        let auth = Fixture.mail("auth", "2026-10-04", .authorization, from: paypal, name: "Paper Ledger")
        #expect(build([auth]).dismissed.map(\.reason) == [.noBillingEvidence])
        #expect(build([auth]).candidates.isEmpty)
        let charge = Fixture.mail("charge", "2026-10-05", from: paypal, name: "Paper Ledger", amount: "10")
        let result = build([auth, charge])
        #expect(result.candidates.isEmpty)
        #expect(result.dismissed.map(\.reason) == [.oneOff])
        #expect(result.dismissed.first?.basis.contains("authorization") == true)
    }

    // 5
    @Test func longStoppedSeriesHasEnded() throws {
        let result = build(Fixture.series("old", from: "2023-01-03", count: 18, sender: streamly))
        #expect(result.candidates.isEmpty)
        let dismissal = try #require(result.dismissed.first)
        #expect(dismissal.reason == .ended)
        #expect(dismissal.basis.contains("the last on 3 Jun 2024"))
    }

    @Test func overdueThresholds() throws {
        // Expected 20 Nov, 11 days late: still a candidate, one level lower, and says so.
        let late = build(Fixture.series("late", from: "2026-06-20", count: 5, sender: streamly))
        let candidate = try #require(late.candidates.first)
        #expect(candidate.confidence == .likely)
        #expect(candidate.basis.contains("the payment expected around 20 Nov 2026 was not seen"))
        #expect(candidate.nextCharge == nil)
        // Expected 27 Nov, 4 days late: within grace.
        let grace = try #require(build(Fixture.series("g", from: "2026-06-27", count: 5, sender: streamly)).candidates.first)
        #expect(grace.confidence == .confirmed && !grace.basis.contains("not seen"))
        // Expected 10 Oct, 52 days late: ended.
        let gone = build(Fixture.series("gone", from: "2026-05-10", count: 5, sender: streamly))
        #expect(gone.candidates.isEmpty && gone.dismissed.map(\.reason) == [.ended])
        // Yearly: 40 days late is overdue, 100 days late has ended.
        let yearly = [Fixture.mail("a", "2024-10-22", from: streamly, amount: "50"),
                      Fixture.mail("b", "2025-10-22", from: streamly, amount: "50")]
        #expect(build(yearly).candidates.first?.basis.contains("not seen") == true)
        #expect(build(yearly, asOf: Fixture.day("2027-01-30")).dismissed.map(\.reason) == [.ended])
    }

    @Test func quarterlyAndTwoYearLapse() throws {
        // Quarterly: grace 18 days, lapse 109 days late.
        let quarterly = build(Fixture.series("q", from: "2025-08-15", count: 4, months: 3, sender: streamly))
        #expect(quarterly.candidates.first?.basis.contains("expected around 15 Aug 2026 was not seen") == true)
        let lapsed = build(Fixture.series("q", from: "2025-08-10", count: 4, months: 3, sender: streamly))
        #expect(lapsed.candidates.isEmpty && lapsed.dismissed.map(\.reason) == [.ended])
        // Every two years: lapse 183 days late.
        let biennial = build(Fixture.series("b", from: "2020-07-15", count: 3, months: 24, sender: streamly))
        let candidate = try #require(biennial.candidates.first)
        #expect(candidate.cycle == .everyTwoYears && candidate.basis.contains("was not seen"))
        let gone = build(Fixture.series("b", from: "2020-05-01", count: 3, months: 24, sender: streamly))
        #expect(gone.candidates.isEmpty && gone.dismissed.map(\.reason) == [.ended])
    }

    @Test func lonelyReceiptStaysForThirteenMonths() throws {
        let kept = build([Fixture.mail("a", "2025-11-10", from: streamly, amount: "9.99", cycle: .monthly)])
        let candidate = try #require(kept.candidates.first)
        #expect(candidate.confidence == .review && candidate.price == Decimal(string: "9.99") && candidate.cycle == .monthly)
        #expect(candidate.basis.hasPrefix("Only one payment mail of 9.99 EUR was found, on 10 Nov 2025, with a monthly cycle"))
        let gone = build([Fixture.mail("a", "2025-10-20", from: streamly, amount: "9.99", cycle: .monthly)])
        #expect(gone.candidates.isEmpty && gone.dismissed.map(\.reason) == [.ended])
    }

    @Test func undatedInvoicesTakeTheUsualDebitDelay() throws {
        let sender = "Tellus Telecom <fatture@tellustelecom.example>"
        let evidence = (0..<8).map { index -> MailEvidence in
            let issued = Fixture.shift("2026-03-21", months: index)
            let read = index.isMultiple(of: 2)
            return Fixture.mail("i\(index)", issued, .upcomingCharge, from: sender, amount: read ? "3\(index).00" : nil,
                                next: read ? Fixture.shift(issued, days: 16) : nil, certainty: read ? .stated : .inferred)
        }
        let candidate = try #require(build(evidence).candidates.first)
        #expect(candidate.cycle == .monthly && candidate.basis.hasPrefix("Eight monthly billing notices"))
    }

    // 6
    @Test func intermediaryAndDirectReportsCollapse() throws {
        let netflix = "Netflix <info@account.netflix.com>"
        var evidence = [MailEvidence]()
        for month in 0..<4 {
            let date = Fixture.shift("2026-08-05", months: month)
            evidence.append(Fixture.mail("pp-\(month)", date, from: paypal, name: "NETFLIX SERVICES ITALY SRL",
                                         amount: "17.99", reference: "PP-\(month)"))
            // The merchant's own receipt: same reference one month, a day later the others.
            evidence.append(Fixture.mail("nf-\(month)", month == 0 ? date : Fixture.shift(date, days: 1), from: netflix,
                                         amount: "17.99", reference: month == 0 ? "PP-0" : "NF-\(month)"))
            evidence.append(Fixture.mail("plan-\(month)", Fixture.shift(date, days: 2), from: netflix,
                                         product: "Premium", amount: "17.99"))
        }
        let result = build(evidence)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.merchant.name == "Netflix")
        #expect(candidate.merchant.domain == "netflix.com")
        #expect(candidate.basis.hasPrefix("Four monthly payments"))
        #expect(candidate.evidence.count == 12)
        #expect(candidate.confidence == .confirmed && candidate.product == "Premium")
    }

    // 7
    @Test func cancellationWithDifferentLabelAppliesToTheMerchant() throws {
        let sender = "Cloudbox <billing@cloudbox.example>"
        let charges = Fixture.series("c", from: "2026-07-03", count: 5, sender: sender, product: "Cloudbox 2 TB Monthly", amount: "9.99")
        let withAccess = charges + [Fixture.mail("cancel", "2026-11-20", .cancelled, from: sender, product: "Pro storage plan", access: "2026-12-03")]
        let cancelled = try #require(build(withAccess).candidates.first)
        #expect(build(withAccess).candidates.count == 1)
        #expect(cancelled.status == .cancelledWithAccess && cancelled.accessEnds == Fixture.day("2026-12-03"))
        #expect(cancelled.nextCharge == nil)
        #expect(cancelled.prefill.status == .cancelled && cancelled.prefill.endsOn?.isoDate == "2026-12-03")
        #expect(cancelled.prefill.billingStoppedOn?.isoDate == "2026-11-20")

        let past = charges + [Fixture.mail("cancel", "2026-11-05", .cancelled, from: sender, product: "Pro storage plan", access: "2026-11-25")]
        #expect(build(past).candidates.isEmpty && build(past).dismissed.map(\.reason) == [.ended])
        // No stated end: access runs to the end of the paid period.
        let absent = charges + [Fixture.mail("cancel", "2026-11-05", .cancelled, from: sender)]
        let paid = try #require(build(absent).candidates.first)
        #expect(paid.status == .cancelledWithAccess && paid.accessEnds == Fixture.day("2026-12-03"))
        #expect(paid.basis.contains("access until 3 Dec 2026 is derived from the monthly payment of 9.99 EUR on 3 Nov 2026"))
        let over = Fixture.series("o", from: "2026-06-03", count: 5, sender: sender, amount: "9.99")
            + [Fixture.mail("cancel", "2026-10-10", .cancelled, from: sender)]
        #expect(build(over).candidates.isEmpty && build(over).dismissed.map(\.reason) == [.ended])

        let revived = absent + [Fixture.mail("again", "2026-11-28", from: sender, product: "Cloudbox 2 TB Monthly", amount: "9.99")]
        let candidate = try #require(build(revived).candidates.first)
        #expect(candidate.status == .active && candidate.lastCharge == Fixture.day("2026-11-28"))
    }

    // 8
    @Test func meteredMonthlyBillVaries() throws {
        let sender = "Tellus Telecom <fatture@tellustelecom.example>"
        let amounts = ["29.90", "31.20", "30.05", "33.10", "28.75", "30.40"]
        let result = build(Fixture.series("bill", from: "2026-06-12", count: 6, sender: sender, amounts: amounts))
        let candidate = try #require(result.candidates.first)
        #expect(candidate.priceVaries && candidate.confidence == .review)
        #expect(candidate.price == Decimal(string: "30.40") && candidate.cycle == .monthly)
        #expect(candidate.priceTimeline.count == 1)
        #expect(candidate.prefill.reviewLastPayment && candidate.prefill.price == Decimal(string: "30.40"))
    }

    @Test func issuedInvoicesStandInForUnmailedDebits() throws {
        let sender = "Lumen Energia <bollette@lumenenergia.example>"
        let amounts = ["61.20", "58.10", "72.45", "66.00", "59.30"]
        let evidence = (0..<5).map { index in
            let issued = Fixture.shift("2026-03-20", months: 2 * index)
            return Fixture.mail("inv-\(index)", issued, .upcomingCharge, from: sender, amount: amounts[index],
                                next: Fixture.shift(issued, days: 15), reference: "F\(index)")
        } + [Fixture.mail("debit-4", "2026-12-04", from: sender, amount: "59.30", reference: "F4")]
        let result = build(evidence, asOf: Fixture.day("2026-12-06"))
        let candidate = try #require(result.candidates.first)
        #expect(candidate.cycle == .custom(months: 2) && candidate.priceVaries)
        #expect(candidate.price == Decimal(string: "59.30"))
    }

    // 9
    @Test func expiryNagsAloneAreDismissed() {
        let sender = "Hostly <renew@hostly.example>"
        let evidence = [Fixture.mail("n1", "2026-09-01", .other, from: sender, excerpt: "Your domain expires soon"),
                        Fixture.mail("n2", "2026-10-01", .ended, from: sender, product: "example.org", excerpt: "has expired, renew now")]
        let result = build(evidence)
        #expect(result.candidates.isEmpty && result.dismissed.map(\.reason) == [.ended])
        let marketing = build([Fixture.mail("m", "2026-11-01", .other, from: sender)])
        #expect(marketing.candidates.isEmpty && marketing.dismissed.map(\.reason) == [.noBillingEvidence])
    }

    // 10
    @Test func singleChargeWithStatedYearlyCycle() throws {
        let sender = "Shield VPN <billing@shieldvpn.example>"
        let result = build([Fixture.mail("y", "2026-03-01", from: sender, amount: "89.00", cycle: .yearly, next: "2027-03-01")])
        let candidate = try #require(result.candidates.first)
        // Round 5: one charge without corroboration is review, stated terms or not.
        #expect(candidate.cycle == .yearly && candidate.confidence == .review)
        #expect(candidate.nextCharge == Fixture.day("2027-03-01") && candidate.price == 89)
        #expect(candidate.basis == "One payment of 89.00 EUR on 1 Mar 2026 with a stated yearly cycle.")
        let implied = build([Fixture.mail("y", "2026-03-01", from: sender, amount: "89.00", next: "2027-03-01")])
        #expect(implied.candidates.first?.cycle == .yearly)
    }

    // 11
    @Test func refundedChargeIsDismissed() {
        let sender = "Pixel Forge <billing@pixelforge.example>"
        let evidence = [Fixture.mail("c", "2026-11-10", from: sender, amount: "12.00", cycle: .monthly),
                        Fixture.mail("r", "2026-11-12", .refund, from: sender, amount: "12.00")]
        let result = build(evidence)
        #expect(result.candidates.isEmpty && result.dismissed.map(\.reason) == [.refunded])
    }

    // 12
    @Test func fixedFeeSurvivesExtraPayments() throws {
        let sender = "Fleet Mobile <billing@fleetmobile.example>"
        let fixed = Fixture.series("fee", from: "2026-06-08", count: 6, sender: sender, amount: "9.99")
        let extras = [("t1", "2026-06-21", "5.00"), ("t2", "2026-08-02", "20.00"), ("t3", "2026-08-30", "15.00"),
                      ("t4", "2026-10-17", "10.00"), ("t5", "2026-11-25", "25.00")]
            .map { Fixture.mail($0.0, $0.1, from: sender, product: "Top-up", amount: $0.2) }
        let result = build(fixed + extras)
        #expect(result.candidates.count == 1)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.price == Decimal(string: "9.99") && candidate.cycle == .monthly && !candidate.priceVaries)
        #expect(candidate.lastCharge == Fixture.day("2026-11-08"))
        #expect(candidate.basis.contains("five other payments"))
    }

    // 13
    @Test func concurrentContractsSplit() {
        let sender = "Desk Suite <billing@desksuite.example>"
        let byReference = Fixture.series("a", from: "2026-07-02", count: 5, sender: sender, amount: "10.00")
            .map { withSubscription($0, "SUB-A") }
            + Fixture.series("b", from: "2026-07-18", count: 5, sender: sender, amount: "5.00").map { withSubscription($0, "SUB-B") }
        #expect(build(byReference).candidates.count == 2)

        let byProduct = Fixture.series("seat", from: "2026-07-02", count: 5, sender: sender, product: "Business Seat", amount: "12.00")
            + Fixture.series("store", from: "2026-07-18", count: 5, sender: sender, product: "Storage Add-on", amount: "3.00")
        let split = build(byProduct)
        #expect(split.candidates.count == 2)
        #expect(Set(split.candidates.compactMap(\.price)) == [12, 3])

        // An upgrade changes the label but not the contract.
        let upgrade = Fixture.series("starter", from: "2026-04-02", count: 4, sender: sender, product: "Starter", amount: "6.00")
            + Fixture.series("team", from: "2026-08-02", count: 4, sender: sender, product: "Team", amount: "15.00")
        let single = build(upgrade)
        #expect(single.candidates.count == 1)
        #expect(single.candidates.first?.priceTimeline.map(\.price) == [6, 15])
        #expect(single.candidates.first?.product == "Team")
    }

    @Test func ambiguousEventBetweenTwoContractsIsNotAttributed() {
        let sender = "Google Play <googleplay-noreply@google.com>"
        let one = Fixture.mail("one", "2026-11-09", from: sender, name: "Paper Apps", amount: "12", cycle: .monthly, subscription: "GPA.1")
        let two = Fixture.mail("two", "2026-11-09", from: sender, name: "Paper Apps", amount: "12", cycle: .monthly, subscription: "GPA.2")
        let cancel = Fixture.mail("cancel", "2026-11-10", .cancelled, from: sender, name: "Paper Apps", access: "2026-12-02")
        let result = build([one, two, cancel], asOf: Fixture.day("2026-11-16"))
        #expect(result.candidates.count == 2)
        #expect(result.candidates.allSatisfy { $0.status == .active && $0.evidence.count == 1 })
        #expect(result.dismissed.map(\.reason) == [.ended])
    }

    // 14
    @Test func unnamedMerchantBehindIntermediaryIsKeptPerProduct() throws {
        let backup = Fixture.series("bk", from: "2026-07-14", count: 5, sender: paypal, product: "Cloud Backup", amount: "4.99")
        let editor = [Fixture.mail("ed", "2026-05-02", from: paypal, product: "Photo Editor", amount: "39.99", cycle: .yearly)]
        let stray = [Fixture.mail("x1", "2026-09-02", from: paypal, amount: "7.00"), Fixture.mail("x2", "2026-10-19", from: paypal, amount: "3.00")]
        let result = build(backup + editor + stray)
        #expect(result.candidates.count == 2)
        let names = Set(result.candidates.map(\.merchant.name))
        #expect(names == ["Cloud Backup", "Photo Editor"])
        #expect(result.candidates.allSatisfy { $0.basis.contains("billed via PayPal") })
        let first = try #require(result.candidates.first { $0.merchant.name == "Cloud Backup" })
        #expect(first.prefill.name == "Cloud Backup")
        #expect(first.merchant.key != result.candidates.first { $0.merchant.name == "Photo Editor" }?.merchant.key)
        #expect(result.dismissed.count == 2 && result.dismissed.allSatisfy { $0.reason == .oneOff })
    }

    // 15
    @Test func cadencesAreRecognized() {
        let sender = "Cadence Lab <billing@cadencelab.example>"
        func cycle(_ evidence: [MailEvidence], asOf: String = "2026-12-01") -> BillingCycle? {
            build(evidence, asOf: Fixture.day(asOf)).candidates.first?.cycle
        }
        #expect(cycle(Fixture.series("4w", from: "2026-06-30", count: 6, days: 28, sender: sender)) == .everyFourWeeks)
        #expect(cycle(Fixture.series("w", from: "2026-10-20", count: 6, days: 7, sender: sender)) == .weekly)
        #expect(cycle(Fixture.series("q", from: "2025-12-15", count: 4, months: 3, sender: sender)) == .quarterly)
        #expect(cycle(Fixture.series("2y", from: "2023-06-01", count: 2, months: 24, sender: sender)) == .everyTwoYears)
        #expect(cycle(Fixture.series("m", from: "2026-01-31", count: 10, sender: sender)) == .monthly)
    }

    // 16
    @Test func directDebitWithoutReceiptsNeedsReview() throws {
        let sender = "Iron Gym <soci@irongym.example>"
        let started = Fixture.mail("start", "2026-02-01", .started, from: sender, amount: "39.00", cycle: .monthly)
        let later = Fixture.mail("news", "2026-10-15", .other, from: sender)
        let candidate = try #require(build([started, later]).candidates.first)
        #expect(candidate.confidence == .review && candidate.price == 39 && candidate.cycle == .monthly)
        #expect(candidate.basis.contains("no payment mails were found") && candidate.basis.contains("confirm it is still active"))

        let intro = Fixture.mail("start", "2026-02-01", .started, from: sender, amount: "19.00", cycle: .monthly,
                                 excerpt: "Introductory price for the first 3 months")
        let introCandidate = try #require(build([intro, later]).candidates.first)
        #expect(introCandidate.price == nil && introCandidate.cycle == .monthly)
        #expect(introCandidate.prefill.price == nil && introCandidate.prefill.cycle == .monthly)

        // No contact for longer than two cycles and at least six months: dropped.
        let silent = build([Fixture.mail("start", "2025-01-10", .started, from: sender, amount: "39.00", cycle: .monthly),
                            Fixture.mail("news", "2025-03-02", .other, from: sender)])
        #expect(silent.candidates.isEmpty && silent.dismissed.map(\.reason) == [.noBillingEvidence])
        #expect(silent.dismissed.first?.basis.contains("2 Mar 2025") == true)
    }

    // 17
    @Test func trialWithFutureFirstCharge() throws {
        let sender = "Lingo Owl <hello@lingoowl.example>"
        let trial = Fixture.mail("t", "2026-11-25", .started, from: sender, amount: "12.99", cycle: .monthly, next: "2026-12-09")
        let candidate = try #require(build([trial]).candidates.first)
        #expect(candidate.status == .trial && candidate.nextCharge == Fixture.day("2026-12-09"))
        #expect(candidate.prefill.status == .trial && candidate.prefill.nextRenewalDate?.isoDate == "2026-12-09")
        let free = Fixture.mail("t0", "2026-11-25", from: sender, amount: "0.00")
        #expect(build([trial, free]).candidates.first?.status == .trial)
    }

    // 18
    @Test func failedPaymentIsAProblem() throws {
        let evidence = Fixture.series("p", from: "2026-07-20", count: 4, sender: streamly)
            + [Fixture.mail("fail", "2026-11-21", .paymentFailed, from: streamly)]
        let candidate = try #require(build(evidence).candidates.first)
        #expect(candidate.status == .paymentProblem)
        #expect(candidate.basis.contains("a payment failed on 21 Nov 2026"))
    }

    // 19
    @Test func weakestAcceptedPatternAndUnconfirmedPair() throws {
        let yearly = build([Fixture.mail("a", "2025-02-14", from: streamly, amount: "59.00"),
                            Fixture.mail("b", "2026-02-13", from: streamly, amount: "59.00")])
        let candidate = try #require(yearly.candidates.first)
        #expect(candidate.cycle == .yearly && candidate.confidence == .review)
        #expect(candidate.prefill.reviewLastPayment)
        let monthly = build([Fixture.mail("a", "2026-10-14", from: streamly, amount: "5.00"),
                             Fixture.mail("b", "2026-11-14", from: streamly, amount: "5.00")])
        #expect(monthly.candidates.isEmpty)
        #expect(monthly.dismissed.first?.basis.contains("not yet enough") == true)
        let stated = build([Fixture.mail("a", "2026-10-14", from: streamly, amount: "5.00"),
                            Fixture.mail("b", "2026-11-14", from: streamly, amount: "5.00", cycle: .monthly)])
        #expect(stated.candidates.first?.confidence == .likely)
    }

    // 20
    @Test func inferredSiblingsCountForCadenceOnly() throws {
        var evidence = Fixture.series("s", from: "2026-09-03", count: 3, sender: streamly, amount: "9.99")
        for (index, date) in ["2026-06-03", "2026-07-03", "2026-08-03"].enumerated() {
            evidence.append(Fixture.mail("i\(index)", date, from: streamly, amount: index == 0 ? "99.00" : nil, certainty: .inferred))
        }
        let candidate = try #require(build(evidence).candidates.first)
        #expect(candidate.confidence == .confirmed && candidate.basis.hasPrefix("Six monthly payments"))
        #expect(candidate.price == Decimal(string: "9.99") && !candidate.priceVaries)
        #expect(candidate.priceTimeline.count == 1)

        let unread = (0..<5).map { Fixture.mail("u\($0)", Fixture.shift("2026-07-03", months: $0), from: streamly, certainty: .inferred) }
        let unpriced = try #require(build(unread).candidates.first)
        #expect(unpriced.price == nil && unpriced.confidence == .review && unpriced.cycle == .monthly)
        #expect(unpriced.prefill.price == nil && !unpriced.prefill.reviewLastPayment)
    }

    // 21
    @Test func futureChargeDateKeepsSeriesCurrent() throws {
        let charges = Fixture.series("s", from: "2026-04-15", count: 5, sender: streamly)
        #expect(build(charges).candidates.isEmpty)
        let reminder = Fixture.mail("r", "2026-11-28", .upcomingCharge, from: streamly, amount: "9.99", next: "2026-12-15")
        let candidate = try #require(build(charges + [reminder]).candidates.first)
        #expect(candidate.nextCharge == Fixture.day("2026-12-15"))
    }

    @Test func statedCycleAgainstObservedIntervals() throws {
        // Repeated monthly intervals beat an old "yearly" statement.
        var evidence = Fixture.series("m", from: "2026-07-05", count: 5, sender: streamly)
        evidence[0] = Fixture.mail("m-0", "2026-07-05", from: streamly, amount: "9.99", cycle: .yearly)
        #expect(build(evidence).candidates.first?.cycle == .monthly)
        // A single ambiguous interval yields to the stated cycle.
        let pair = [Fixture.mail("a", "2026-09-20", from: streamly, amount: "9.99"),
                    Fixture.mail("b", "2026-11-02", from: streamly, amount: "9.99", cycle: .monthly)]
        let candidate = try #require(build(pair).candidates.first)
        #expect(candidate.cycle == .monthly && candidate.lastCharge == Fixture.day("2026-11-02"))
    }

    @Test func mixedCurrenciesNeverAverage() throws {
        let evidence = Fixture.series("u", from: "2026-05-10", count: 3, sender: streamly, amount: "10.99", currency: "USD")
            + Fixture.series("e", from: "2026-08-10", count: 4, sender: streamly, amount: "9.99", currency: "EUR")
        let candidate = try #require(build(evidence).candidates.first)
        #expect(candidate.price == Decimal(string: "9.99") && candidate.currency == "EUR")
        #expect(candidate.confidence == .review)
        #expect(candidate.priceTimeline.map(\.currency) == ["USD", "EUR"])
        #expect(candidate.basis.contains("different currencies"))
    }

    @Test func pricePrefillFollowsConfidence() throws {
        let confirmed = try #require(build(Fixture.series("s", from: "2026-07-15", count: 5, sender: streamly)).candidates.first)
        let prefill = confirmed.prefill
        #expect(prefill.name == "Streamly" && prefill.price == Decimal(string: "9.99") && prefill.currency == "EUR")
        #expect(prefill.cycle == .monthly && !prefill.requiresCycleSelection && !prefill.reviewLastPayment)
        #expect(prefill.status == .active && prefill.nextRenewalDate?.isoDate == "2026-12-15")
        #expect(prefill.website == "streamly.example" && prefill.priceTimeline.count == 1)

        let noCycle = Fixture.mail("t", "2026-11-25", .started, from: streamly, next: "2026-12-09")
        let open = try #require(build([noCycle]).candidates.first).prefill
        #expect(open.requiresCycleSelection && open.cycle == nil && open.price == nil)
    }

    @Test func oldPayPalScenarios() {
        // Weekly equal payments with a long hole cannot be thinned to a monthly or yearly pattern.
        let dates = ["2025-11-26", "2025-12-03", "2025-12-10", "2025-12-17", "2025-12-24", "2025-12-31",
                     "2026-01-07", "2026-01-14", "2026-01-21", "2026-01-28", "2026-02-04", "2026-02-11",
                     "2026-02-18", "2026-02-25", "2026-03-04", "2026-03-11", "2026-03-18", "2026-03-25",
                     "2026-11-25", "2026-12-02"]
        let weekly = dates.map { Fixture.mail($0, $0, from: paypal, name: "Paper Ledger", amount: "10") }
        #expect(build(weekly, asOf: Fixture.day("2026-12-06")).candidates.isEmpty)
        // Different amounts at monthly intervals with a currency switch: never one price.
        let variable = [Fixture.mail("a", "2026-01-04", from: paypal, name: "Paper Ledger", amount: "10"),
                        Fixture.mail("b", "2026-02-04", from: paypal, name: "Paper Ledger", amount: "11"),
                        Fixture.mail("c", "2026-03-04", from: paypal, name: "Paper Ledger", amount: "12"),
                        Fixture.mail("d", "2026-04-04", from: paypal, name: "Paper Ledger", amount: "10", currency: "USD")]
        let result = build(variable, asOf: Fixture.day("2026-04-05"))
        #expect(result.candidates.allSatisfy { $0.confidence == .review })
        // A transaction copy forwarded days later is the same payment.
        let copies = Fixture.series("m", from: "2026-01-31", count: 4, sender: paypal, name: "Paper Ledger")
            .enumerated().map { withReference($0.element, "T\($0.offset)") }
            + [withReference(Fixture.mail("copy", "2026-04-08", from: paypal, name: "Paper Ledger", amount: "9.99"), "T2")]
        let deduped = build(copies, asOf: Fixture.day("2026-05-04"))
        #expect(deduped.candidates.first?.basis.hasPrefix("Four monthly payments") == true)
    }

    @Test func resultIsIndependentOfInputOrder() {
        let evidence = LedgerCorpus.mailbox.flatMap(\.evidence)
        let reference = summary(build(evidence))
        var generator = SeededGenerator(seed: 7)
        for _ in 0..<3 {
            #expect(summary(build(evidence.shuffled(using: &generator))) == reference)
        }
        #expect(summary(build(evidence.reversed())) == reference)
    }

    @Test func candidatesAreSortedByConfidenceThenRecency() {
        let candidates = build(LedgerCorpus.mailbox.flatMap(\.evidence)).candidates
        for (lhs, rhs) in zip(candidates, candidates.dropFirst()) {
            #expect(lhs.confidence > rhs.confidence ||
                    (lhs.confidence == rhs.confidence && lhs.evidence[0].date >= rhs.evidence[0].date))
        }
        for candidate in candidates {
            #expect(zip(candidate.evidence, candidate.evidence.dropFirst()).allSatisfy { $0.date >= $1.date })
            #expect(candidate.basis.hasSuffix(".") && !candidate.basis.isEmpty)
        }
    }

    private func summary(_ result: LedgerResult) -> [String] {
        result.candidates.map { "\($0.id)|\($0.merchant.name)|\($0.basis)|\($0.evidence.map(\.id))" }
            + result.dismissed.map { "\($0.id)|\($0.merchant.name)|\($0.basis)|\($0.evidence.map(\.id))" }
    }

    private func withSubscription(_ item: MailEvidence, _ reference: String) -> MailEvidence {
        var copy = item
        copy.subscriptionReference = reference
        return copy
    }

    private func withReference(_ item: MailEvidence, _ reference: String) -> MailEvidence {
        var copy = item
        copy.reference = reference
        return copy
    }
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// Shapes from a first run on a real mailbox, rebuilt with invented merchants and people.
struct LedgerLiveRunTests {
    private let asOf = Fixture.asOf
    private let paypal = "PayPal <service@paypal.it>"
    private let apple = "Apple <no_reply@email.apple.com>"

    private func build(_ evidence: [MailEvidence], asOf: Date? = nil) -> LedgerResult {
        SubscriptionLedger.build(from: evidence, asOf: asOf ?? self.asOf)
    }

    // 1. A failed payment needs a contract to attach to.
    @Test func loneFailedPaymentIsNotASubscription() throws {
        let sender = "Sendwise <alerts@sendwise.example>"
        let failure = Fixture.mail("fail", "2026-11-25", .paymentFailed, from: sender)
        let alone = build([failure])
        #expect(alone.candidates.isEmpty)
        #expect(alone.dismissed.map(\.reason) == [.noBillingEvidence])
        #expect(alone.dismissed.first?.basis == "A payment failed on 25 Nov 2026, but no charge, contract or billing cycle with this merchant was found.")

        let started = Fixture.mail("start", "2026-10-01", .started, from: sender, cycle: .monthly)
        let contract = try #require(build([started, failure]).candidates.first)
        #expect(contract.status == .paymentProblem)
        let charges = Fixture.series("c", from: "2026-07-24", count: 4, sender: sender, amount: "6.00")
        #expect(build(charges + [failure]).candidates.first?.status == .paymentProblem)
    }

    // 2. Round 4 reverses round 3: a start is trustworthy, so any later mail from the merchant,
    // payments included, is contact that keeps it for review.
    @Test func oldStartWithLaterPaymentsStaysForReview() throws {
        let sender = "Harbor Storage <conti@harborstorage.example>"
        let start = Fixture.mail("start", "2023-06-01", .started, from: sender, amount: "36.00", cycle: .yearly)
        let payments = [Fixture.mail("p1", "2026-02-10", from: sender, amount: "12.50"),
                        Fixture.mail("p2", "2026-07-25", from: sender, amount: "7.00")]
        let kept = try #require(build([start] + payments).candidates.first)
        #expect(kept.confidence == .review && kept.price == 36 && kept.cycle == .yearly)
        #expect(kept.basis == "A contract of 36.00 EUR started on 1 Jun 2023, the merchant was still in contact on 25 Jul 2026, but no payment mails for it were found (two unrelated payments left aside); it may be billed by direct debit without receipts; confirm it is still active.")
        #expect(build([start]).dismissed.map(\.reason) == [.noBillingEvidence])
        // Contact older than two cycles (at least 13 months) does not.
        let old = [Fixture.mail("p1", "2024-02-10", from: sender, amount: "12.50"), Fixture.mail("p2", "2024-09-25", from: sender, amount: "7.00")]
        let dropped = build([start] + old)
        #expect(dropped.candidates.isEmpty && dropped.dismissed.map(\.reason) == [.noBillingEvidence])
        #expect(dropped.dismissed.first?.basis.contains("nothing from the merchant since 25 Sep 2024 (two unrelated payments left aside)") == true)
    }

    // 3. A yearly pair with a stray payment.
    @Test func yearlyPairWithStrayPayment() throws {
        let sender = "Nimbus Host <billing@nimbushost.example>"
        let evidence = [Fixture.mail("h1", "2025-01-20", from: sender, amount: "96.00"),
                        Fixture.mail("h2", "2026-01-18", from: sender, amount: "102.70"),
                        Fixture.mail("h3", "2026-03-02", from: sender, amount: "24.00")]
        let result = build(evidence)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.cycle == .yearly && candidate.confidence == .review)
        #expect(candidate.price == Decimal(string: "102.70") && !candidate.priceVaries)
        #expect(candidate.nextCharge == Fixture.day("2027-01-18"))
        #expect(candidate.basis == "Two yearly payments, 102.70 EUR since 18 Jan 2026 (96.00 EUR before), the last on 18 Jan 2026 (one other payment to this merchant left aside).")
    }

    @Test func yearlyPairDoesNotRescueUsage() {
        // A merchant paid often always holds some pair about a year apart.
        let sender = "Corner Deli <ordini@cornerdeli.example>"
        var date = "2025-01-04"
        var usage = [MailEvidence]()
        for index in 0..<30 {
            usage.append(Fixture.mail("d\(index)", date, from: sender, amount: String(format: "%.2f", 14 + Double(index) * 1.37)))
            date = Fixture.shift(date, days: 9 + index * 5 % 17)
        }
        usage.append(Fixture.mail("dx", Fixture.shift("2025-01-04", days: 365), from: sender, amount: "14.00"))
        let busy = build(usage)
        #expect(busy.candidates.isEmpty && busy.dismissed.map(\.reason) == [.usage])

        // A person paid twice a year apart by chance, at very different amounts.
        let person = "Giada Ferri <giada.ferri@gmail.com>"
        let twice = build([Fixture.mail("g1", "2025-04-10", from: person, amount: "300.00"),
                           Fixture.mail("g2", "2026-04-12", from: person, amount: "80.00")])
        #expect(twice.candidates.isEmpty && twice.dismissed.map(\.reason) == [.usage])
        #expect(twice.dismissed.first?.basis.contains("very different amounts") == true)
        let thrice = build([Fixture.mail("g1", "2025-04-10", from: person, amount: "300.00"),
                            Fixture.mail("g2", "2026-04-12", from: person, amount: "80.00"),
                            Fixture.mail("g3", "2026-06-01", from: person, amount: "150.00")])
        #expect(thrice.candidates.isEmpty && thrice.dismissed.map(\.reason) == [.usage])
        // Three equal amounts at odd times are usage, not a yearly pair with a stray.
        let equal = build([Fixture.mail("e1", "2025-04-10", from: person, amount: "70.00"),
                           Fixture.mail("e2", "2025-09-01", from: person, amount: "70.00"),
                           Fixture.mail("e3", "2026-04-12", from: person, amount: "70.00")])
        #expect(equal.candidates.isEmpty && equal.dismissed.map(\.reason) == [.usage])
    }

    // 4. A plan upgrade is a fixed price with a step, even when the old price wandered.
    @Test func planUpgradeIsAFixedPriceWithAStep() throws {
        let sender = "Quanta Notes <billing@quantanotes.example>"
        let old = ["21.96", "22.10", "21.84", "22.31", "21.79", "22.05", "21.90", "22.18", "21.88", "22.02"]
        let evidence = Fixture.series("q", from: "2025-10-05", count: 14, sender: sender, amounts: old + Array(repeating: "109.80", count: 4))
        let candidate = try #require(build(evidence).candidates.first)
        #expect(!candidate.priceVaries && candidate.price == Decimal(string: "109.80") && candidate.cycle == .monthly)
        #expect(candidate.priceTimeline.map(\.price) == [Decimal(string: "22.02")!, Decimal(string: "109.80")!])
        #expect(candidate.priceTimeline.last?.effectiveFrom.isoDate == "2026-08-05")
        #expect(candidate.confidence == .confirmed)
        #expect(candidate.basis == "14 monthly payments, 109.80 EUR since 5 Aug 2026 (22.02 EUR before), the last on 5 Nov 2026.")

        // Three levels with the latest two agreeing are steps too; alternating levels are a metered bill.
        let steps = Fixture.series("s", from: "2026-05-05", count: 7, sender: sender,
                                   amounts: ["10.00", "10.00", "15.00", "15.00", "20.00", "20.00", "20.00"])
        let stepped = try #require(build(steps).candidates.first)
        #expect(!stepped.priceVaries && stepped.priceTimeline.map(\.price) == [10, 15, 20])
        let metered = Fixture.series("m", from: "2026-05-05", count: 7, sender: sender,
                                     amounts: ["40.00", "52.00", "40.00", "61.00", "45.00", "58.00", "58.00"])
        #expect(try #require(build(metered).candidates.first).priceVaries)
    }

    // 5. A renewal notice followed by a cancellation was never paid.
    @Test func cancellationBeforeANoticedChargeDoesNotExtendAccess() throws {
        let sender = "Quillpad <billing@quillpad.example>"
        let notice = Fixture.mail("n", "2026-10-15", .upcomingCharge, from: sender, amount: "89.88", cycle: .yearly)
        let cancel = Fixture.mail("c", "2026-10-15", .cancelled, from: sender)
        let sameDay = build([notice, cancel])
        #expect(sameDay.candidates.isEmpty && sameDay.dismissed.map(\.reason) == [.ended])
        #expect(sameDay.dismissed.first?.basis == "Cancelled on 15 Oct 2026; no payment was found for the charge of 89.88 EUR announced for 15 Oct 2026.")

        let dated = Fixture.mail("n", "2026-10-15", .upcomingCharge, from: sender, amount: "89.88", cycle: .yearly, next: "2026-10-29")
        let beforeDue = build([dated, cancel])
        #expect(beforeDue.candidates.isEmpty && beforeDue.dismissed.map(\.reason) == [.ended])

        // With an earlier charge, access runs only to the end of the period already paid.
        let paid = Fixture.mail("p", "2025-12-20", from: sender, amount: "89.88", cycle: .yearly)
        let renewal = Fixture.mail("n", "2026-11-25", .upcomingCharge, from: sender, amount: "89.88", cycle: .yearly, next: "2026-12-20")
        let stop = Fixture.mail("c", "2026-11-26", .cancelled, from: sender)
        let candidate = try #require(build([paid, renewal, stop]).candidates.first)
        #expect(candidate.status == .cancelledWithAccess && candidate.accessEnds == Fixture.day("2026-12-20"))
        #expect(candidate.basis.contains("derived from the yearly payment of 89.88 EUR on 20 Dec 2025"))

        // A notice already due before the cancellation does pay for a period.
        let due = Fixture.mail("n", "2026-09-01", .upcomingCharge, from: sender, amount: "89.88", cycle: .yearly, next: "2026-09-15")
        let late = Fixture.mail("c", "2026-10-01", .cancelled, from: sender)
        let kept = try #require(build([due, late]).candidates.first)
        #expect(kept.status == .cancelledWithAccess && kept.accessEnds == Fixture.day("2027-09-15"))
    }

    // 6. The current cycle and price come from the latest charge.
    @Test func latestChargeSetsCycleAndPrice() throws {
        let monthly = (0..<6).map { Fixture.mail("m\($0)", Fixture.shift("2026-01-10", months: $0), from: apple, product: "Habit Garden", certainty: .inferred) }
        let yearly = Fixture.mail("y", "2026-07-24", from: apple, product: "Habit Garden", amount: "19.99", cycle: .yearly)
        let cancel = Fixture.mail("c", "2026-08-01", .cancelled, from: apple, product: "Habit Garden", access: "2027-07-24")
        let cancelled = try #require(build(monthly + [yearly, cancel]).candidates.first)
        #expect(cancelled.status == .cancelledWithAccess && cancelled.accessEnds == Fixture.day("2027-07-24"))
        #expect(cancelled.cycle == .yearly && cancelled.price == Decimal(string: "19.99"))

        // No stated cycle: the span to the end of access says yearly.
        let unstated = Fixture.mail("y", "2026-07-24", from: apple, product: "Habit Garden", amount: "19.99")
        let spanned = try #require(build(monthly + [unstated, cancel]).candidates.first)
        #expect(spanned.cycle == .yearly && spanned.price == Decimal(string: "19.99"))

        // Active after a switch from priced monthly payments to a yearly one.
        let priced = Fixture.series("p", from: "2026-01-10", count: 6, sender: "Orbit Radio <billing@orbitradio.example>", amount: "2.99")
        let switched = Fixture.mail("py", "2026-07-24", from: "Orbit Radio <billing@orbitradio.example>", amount: "19.99", cycle: .yearly)
        let result = build(priced + [switched])
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let active = try #require(result.candidates.first)
        #expect(active.status == .active && active.cycle == .yearly && active.price == Decimal(string: "19.99"))
        #expect(active.nextCharge == Fixture.day("2027-07-24"))
        #expect(active.basis == "One yearly payment of 19.99 EUR on 24 Jul 2026, after six monthly payments.")
    }

    // 7a. A platform tag in the sender names the carrier.
    @Test func invoicingPlatformTagIsNotTheMerchant() throws {
        let platform = "Lorenzo Gallo [Billbook] <notifiche@billbook.example>"
        let payments = (0..<10).map { index in
            Fixture.mail("pp\(index)", Fixture.shift("2026-01-12", days: index * 29 + index * index), from: paypal,
                         name: "Lorenzo Gallo", amount: "\(300 + index * 15).00")
        }
        let invoices = (0..<3).map { Fixture.mail("inv\($0)", Fixture.shift("2026-03-02", months: 3 * $0), .upcomingCharge, from: platform,
                                                  amount: "450.00", next: Fixture.shift("2026-03-02", months: 3 * $0, days: 10)) }
        let other = (0..<2).map { Fixture.mail("sc\($0)", Fixture.shift("2026-04-02", months: 4 * $0), .upcomingCharge,
                                               from: "Sara Conti [Billbook] <notifiche@billbook.example>", amount: "120.00") }
        let result = build(payments + invoices + other)
        // Every mail about the freelancer lands in one entry, and nobody else's does.
        let groups = result.candidates.map { Set($0.evidence.map(\.messageID)) } + result.dismissed.map { Set($0.evidence.map(\.messageID)) }
        let ids = Set((payments + invoices).filter { $0.date <= asOf }.map(\.messageID))
        #expect(groups.filter { !$0.isDisjoint(with: ids) } == [ids])
        let entries = result.candidates.map(\.merchant) + result.dismissed.map(\.merchant)
        let gallo = entries.filter { $0.name.contains("Gallo") }
        #expect(gallo.count == 1)
        #expect(gallo.first?.name == "Lorenzo Gallo" && gallo.first?.domain == nil)
        #expect(entries.contains { $0.name == "Sara Conti" })
        #expect(entries.allSatisfy { !$0.name.contains("[") && !$0.name.contains("]") && !$0.name.contains("Billbook") })
    }

    // 7b. One insurer, direct and via PayPal, with a number printed in every mail.
    @Test func perMailNumbersDoNotSplitAContract() throws {
        let direct = "Tutela Assicura <polizze@tutelaassicura.example>"
        var evidence = [
            Fixture.mail("old", "2024-11-28", from: direct, product: "Polizza auto AB123CD 2024", amount: "640.00", cycle: .yearly,
                         subscription: "Q-40001"),
            Fixture.mail("d1", "2025-12-10", from: direct, product: "Rinnovo auto AB123CD", amount: "58.00", cycle: .monthly,
                         subscription: "Q-50011"),
            Fixture.mail("d2", "2026-01-10", from: direct, product: "Rata polizza 50012", amount: "58.00", subscription: "Q-50012"),
        ]
        for month in 0..<10 {
            evidence.append(Fixture.mail("pp\(month)", Fixture.shift("2026-02-10", months: month), from: paypal,
                                         name: "TUTELA ASSICURA SPA", product: "Ordine \(7701 + month)", amount: "58.00"))
        }
        let result = build(evidence)
        #expect(result.candidates.count + result.dismissed.count == 1)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.cycle == .monthly && candidate.price == 58 && candidate.merchant.name == "Tutela Assicura")
        #expect(candidate.basis.contains("one other payment to this merchant left aside"))
    }
}

/// Shapes from a second live scan, rebuilt with invented merchants.
struct LedgerSecondScanTests {
    private let asOf = Fixture.day("2026-12-02")
    private let paypal = "PayPal <service@paypal.it>"

    private func build(_ evidence: [MailEvidence]) -> LedgerResult { SubscriptionLedger.build(from: evidence, asOf: asOf) }

    // 1. An amountless notice for another product does not break a priced yearly pair.
    @Test func amountlessNoticeDoesNotBreakAYearlyPair() throws {
        let direct = "Hostaria <billing@hostaria.example>"
        let evidence = [
            Fixture.mail("h-n25", "2025-02-05", .upcomingCharge, from: direct, amount: "18.29", next: "2025-02-26"),
            Fixture.mail("h-pp25", "2025-02-26", from: paypal, name: "Hostaria", amount: "18.29"),
            Fixture.mail("h-d25", "2025-02-26", from: direct, amount: "18.29"),
            Fixture.mail("h-n26", "2026-02-10", .upcomingCharge, from: direct, amount: "18.29"),
            Fixture.mail("h-pp26", "2026-02-26", from: paypal, name: "Hostaria", amount: "18.29"),
            Fixture.mail("h-d26", "2026-02-26", from: direct, amount: "18.29"),
            Fixture.mail("h-ssl", "2026-03-25", .upcomingCharge, from: direct, product: "SSL certificate", next: "2026-04-08"),
        ]
        let result = build(evidence)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.status == .active && candidate.cycle == .yearly && candidate.price == Decimal(string: "18.29"))
        #expect(candidate.nextCharge == Fixture.day("2027-02-26"))
        #expect(candidate.basis.hasPrefix("Two yearly payments of 18.29 EUR"))
    }

    // 2. A yearly contract with rising prices, a wrong stated cycle, notices and a stray line item.
    @Test func risingYearlyContractSurvivesNoticesAndAStray() throws {
        let sender = "Tutela <polizze@tutela.example>"
        var evidence = [
            Fixture.mail("t-24", "2024-06-29", from: sender, amount: "351.45", cycle: .yearly),
            Fixture.mail("t-25", "2025-06-26", from: sender, amount: "369.04", cycle: .yearly),
            Fixture.mail("t-26", "2026-06-23", from: sender, amount: "459.74", cycle: .monthly),
            Fixture.mail("t-s1", "2025-06-21", from: sender, amount: "58.00", cycle: .monthly),
            Fixture.mail("t-s2", "2025-06-21", from: sender, product: "Rata", amount: "58.00", cycle: .monthly),
        ]
        for (index, date) in ["2026-05-21", "2026-05-28", "2026-06-04", "2026-06-11", "2026-06-14", "2026-06-18", "2026-06-21"].enumerated() {
            evidence.append(Fixture.mail("t-n\(index)", date, .upcomingCharge, from: sender, amount: index < 5 ? "459.74" : nil,
                                         certainty: index < 5 ? .stated : .inferred))
        }
        evidence += ["2025-09-10", "2026-03-15", "2026-10-20"].map { Fixture.mail("t-o\($0)", $0, .other, from: sender) }
        let result = build(evidence)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.status == .active && candidate.cycle == .yearly && !candidate.priceVaries)
        #expect(candidate.price == Decimal(string: "459.74") && candidate.nextCharge == Fixture.day("2027-06-23"))
        #expect(candidate.priceTimeline.map(\.price) == ["351.45", "369.04", "459.74"].map { Decimal(string: $0)! })
        #expect(candidate.basis.contains("459.74 EUR since 23 Jun 2026 (369.04 EUR before)"))
        #expect(candidate.basis.contains("one other payment to this merchant left aside"))
    }

    // 3. A trustworthy start stays while the merchant is still in contact.
    @Test func oldStartWithRecentContactStaysForReview() throws {
        let sender = "FitHaus <club@fithaus.example>"
        var start = Fixture.mail("f-start", "2023-08-29", .started, from: sender, amount: "9.99")
        start.isIntroductoryAmount = true
        var card = Fixture.mail("f-card", "2026-07-17", from: sender, product: "Replacement card", amount: "20.00")
        card.currency = nil
        let result = build([start, card])
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.status == .active && candidate.confidence == .review && candidate.price == nil)
        #expect(candidate.basis.contains("29 Aug 2023") && candidate.basis.contains("17 Jul 2026"))
        #expect(candidate.basis.contains("direct debit") && candidate.basis.contains("price is unknown"))
        // No later contact at all: still dropped.
        #expect(build([start]).dismissed.map(\.reason) == [.noBillingEvidence])
    }

    // 4. `.other` carries no terms.
    @Test func otherEvidenceCarriesNoTerms() {
        let sender = "Studio Legale Rossi <studio.legale.rossi@gmail.com>"
        var evidence = (0..<4).map { Fixture.mail("r\($0)", Fixture.shift("2026-08-03", months: $0), .other, from: sender) }
        evidence[1] = Fixture.mail("r1", "2026-09-03", .other, from: sender, amount: "305.00", cycle: .monthly, next: "2026-12-20")
        let result = build(evidence)
        #expect(result.candidates.isEmpty && result.dismissed.map(\.reason) == [.noBillingEvidence])

        // Nor does it lend a cycle or a next charge to real payments.
        let shop = "Paper Crane <hello@papercrane.example>"
        let pair = [Fixture.mail("a", "2026-10-14", from: shop, amount: "5.00"), Fixture.mail("b", "2026-11-14", from: shop, amount: "5.00"),
                    Fixture.mail("o", "2026-11-20", .other, from: shop, cycle: .monthly, next: "2026-12-14")]
        let lent = build(pair)
        #expect(lent.candidates.isEmpty && lent.dismissed.map(\.reason) == [.oneOff])
    }

    // 5. A start without a charge shows its terms.
    @Test func startOnlyCandidateShowsItsTerms() throws {
        let sender = "Lumo Maps <hello@lumomaps.example>"
        let start = Fixture.mail("s", "2026-07-24", .started, from: sender, amount: "79.99", cycle: .yearly)
        let candidate = try #require(build([start]).candidates.first)
        #expect(candidate.status == .active && candidate.confidence == .review)
        #expect(candidate.cycle == .yearly && candidate.price == Decimal(string: "79.99"))
        #expect(candidate.nextCharge == Fixture.day("2027-07-24"))

        var intro = start
        intro.isIntroductoryAmount = true
        let unknown = try #require(build([intro]).candidates.first)
        #expect(unknown.price == nil && unknown.cycle == .yearly && unknown.basis.contains("price is unknown"))
    }

    // 6. One piece of evidence is never more than review.
    @Test func singleNoticeOrStartIsReview() throws {
        let sender = "Cedar Vault <billing@cedarvault.example>"
        let notice = Fixture.mail("n", "2026-11-20", .upcomingCharge, from: sender, amount: "10.00", cycle: .yearly)
        #expect(try #require(build([notice]).candidates.first).confidence == .review)
        let announced = Fixture.mail("n", "2026-11-20", .upcomingCharge, from: sender, amount: "10.00", cycle: .yearly, next: "2026-12-20")
        #expect(try #require(build([announced]).candidates.first).confidence == .review)
        let trial = Fixture.mail("t", "2026-11-25", .started, from: sender, amount: "12.99", cycle: .monthly, next: "2026-12-09")
        #expect(try #require(build([trial]).candidates.first).confidence == .review)
        // Round 5: so is a single charge with stated terms.
        let charge = Fixture.mail("c", "2026-03-01", from: sender, amount: "89.00", cycle: .yearly, next: "2027-03-01")
        #expect(try #require(build([charge]).candidates.first).confidence == .review)
    }

    // Round 4 review 1. The reader paid early: notices due after the charge are settled by it.
    @Test func earlyPaymentSettlesItsNotices() throws {
        let office = "Tutela Assicura <polizze@tutelassicura.example>"
        let desk = "Sportello Clienti <clienti@tutelassicura.example>"
        var evidence = [
            Fixture.mail("e-24", "2024-06-29", from: office, name: "Tutela Assicura SpA", amount: "351.45", cycle: .yearly),
            Fixture.mail("e-25", "2025-06-26", from: office, name: "Tutela Assicura", amount: "369.04", cycle: .yearly),
            Fixture.mail("e-26", "2026-06-23", from: desk, name: "Agenzia Tutela Nord", amount: "459.74", cycle: .monthly),
            Fixture.mail("e-s1", "2025-06-21", from: office, amount: "58.00", cycle: .monthly),
            Fixture.mail("e-s2", "2025-06-21", from: office, product: "Rata", amount: "58.00", cycle: .monthly),
            Fixture.mail("e-o1", "2025-01-15", .other, from: desk),
            Fixture.mail("e-o2", "2026-10-02", .other, from: office),
        ]
        for date in ["2026-05-21", "2026-05-30", "2026-06-12", "2026-06-17", "2026-06-21"] {
            evidence.append(Fixture.mail("e-n\(date)", date, .upcomingCharge, from: office, amount: "459.74", next: "2026-06-29"))
        }
        for date in ["2026-05-22", "2026-06-07"] {
            evidence.append(Fixture.mail("e-i\(date)", date, .upcomingCharge, from: desk, certainty: .inferred))
        }
        let result = build(evidence)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.status == .active && candidate.cycle == .yearly && candidate.price == Decimal(string: "459.74"))
        #expect(candidate.nextCharge == Fixture.day("2027-06-29") && candidate.confidence >= .review)
        #expect(candidate.lastCharge == Fixture.day("2026-06-23"))
    }

    // Round 4 review 2a. The most frequent name the sender supports; never a bare domain.
    @Test func mostFrequentSupportedNameWins() {
        // The office mails from a bare address; its name is only printed on the evidence.
        let main = "noreply@polinord.example"
        var evidence = (0..<3).map { Fixture.mail("m\($0)", Fixture.shift("2026-06-10", months: $0), from: main, name: "Politecnico Nord", amount: "45.00") }
        evidence += (0..<2).map { Fixture.mail("d\($0)", Fixture.shift("2026-09-10", months: $0), from: "noreply@polinord.example", amount: "45.00") }
        evidence.append(Fixture.mail("s", "2026-11-10", from: "STUDI <studi@polinord.example>", amount: "45.00"))
        evidence.append(Fixture.mail("t", "2026-05-10", from: main, name: "Teatro Civico", amount: "45.00"))
        let result = build(evidence)
        #expect((result.candidates.map(\.merchant.name) + result.dismissed.map(\.merchant.name)) == ["Politecnico Nord"])
        // Only the bare domain and one office name: one item from one of two senders does not
        // stand for the merchant (round 5), so the domain's label, never the domain itself.
        let thin = [Fixture.mail("d", "2026-10-10", from: "noreply@polinord.example", amount: "45.00"),
                    Fixture.mail("s", "2026-11-10", from: "STUDI <studi@polinord.example>", amount: "45.00")]
        #expect((build(thin).candidates.map(\.merchant.name) + build(thin).dismissed.map(\.merchant.name)) == ["Polinord"])
    }

    // Round 4 review 2b. A person forwarding a bill from free mail is not the merchant.
    @Test func freeMailSenderNeverNamesTheMerchant() throws {
        let bill = Fixture.mail("b", "2026-11-20", .upcomingCharge, from: "Lisa Verdi <lisa.verdi97@gmail.com>", name: "Enerluce",
                                amount: "59.21", cycle: .monthly)
        let candidate = try #require(build([bill]).candidates.first)
        #expect(candidate.merchant.name == "Enerluce" && candidate.confidence == .review)
    }

    // Round 4 review 3. One priced notice stays review beside amountless notices and contacts.
    @Test func singlePricedNoticeIsReviewWhateverSurroundsIt() throws {
        let sender = "Cedar Vault <billing@cedarvault.example>"
        var evidence = [Fixture.mail("old", "2026-05-03", .upcomingCharge, from: sender),
                        Fixture.mail("n", "2026-11-20", .upcomingCharge, from: sender, amount: "10.00", cycle: .yearly)]
        evidence += (0..<5).map { Fixture.mail("o\($0)", Fixture.shift("2026-06-01", months: $0), .other, from: sender) }
        let candidate = try #require(build(evidence).candidates.first)
        #expect(candidate.confidence == .review)
    }

    // Round 5, 1. One priced billing event without corroboration is review.
    @Test func loneChargeWithStatedCycleIsReview() throws {
        let airline = "Aerolinea Sud <booking@aerolineasud.example>"
        let lone = Fixture.mail("f", "2026-10-02", from: airline, amount: "188.63", cycle: .yearly)
        #expect(try #require(build([lone]).candidates.first).confidence == .review)
        // Corroborated: a start, a notice for the next period, or a store that only bills subscriptions.
        let start = Fixture.mail("s", "2026-10-01", .started, from: airline, cycle: .yearly)
        #expect(try #require(build([start, lone]).candidates.first).confidence == .likely)
        let renewal = Fixture.mail("r", "2026-11-20", .upcomingCharge, from: airline, amount: "188.63", next: "2027-10-02")
        #expect(try #require(build([lone, renewal]).candidates.first).confidence == .likely)
        let store = Fixture.mail("g", "2026-11-20", from: "Google Play <googleplay-noreply@google.com>", name: "Paper Apps",
                                 amount: "4.49", cycle: .monthly)
        #expect(try #require(build([store]).candidates.first).confidence == .likely)
    }

    // Round 5, 2. A lone amountless charge with only a stated cycle is not offered.
    @Test func loneAmountlessChargeIsNotOffered() {
        let seller = "Biglietti Facili <ordini@bigliettifacili.example>"
        let ticket = build([Fixture.mail("t", "2026-07-25", from: seller, product: "ticket", cycle: .yearly)])
        #expect(ticket.candidates.isEmpty && ticket.dismissed.map(\.reason) == [.oneOff])
        let festival = build([Fixture.mail("w", "2026-01-14", from: seller, product: "festival pass", cycle: .weekly)])
        #expect(festival.candidates.isEmpty && festival.dismissed.map(\.reason) == [.oneOff])
        // Amountless series and amountless starts stay as they are.
        let series = (0..<4).map { Fixture.mail("u\($0)", Fixture.shift("2026-08-03", months: $0), from: seller, certainty: .inferred) }
        #expect(build(series).candidates.first?.cycle == .monthly)
        let start = Fixture.mail("s", "2026-10-01", .started, from: seller, cycle: .monthly)
        #expect(!build([start]).candidates.isEmpty)
    }

    // Round 5, 3. A name on one item from one of several senders does not beat the domain.
    @Test func domainLabelBeatsAOneOffOfficeName() {
        let addresses = ["riduzione.tasse@polinord.example", "segreteria@polinord.example", "noreply@polinord.example", "pagamenti@polinord.example"]
        var evidence = (0..<7).map { Fixture.mail("i\($0)", Fixture.shift("2026-04-10", months: $0), from: addresses[$0 % 4],
                                                  name: "polinord.example", amount: "\(150 + $0 * 7).00") }
        evidence.append(Fixture.mail("auto", "2026-11-12", .other, from: "STUDI - Noreply <noreply@polinord.example>", name: "STUDI"))
        let result = build(evidence)
        #expect((result.candidates.map(\.merchant.name) + result.dismissed.map(\.merchant.name)) == ["Polinord"])
    }

    // Round 5b, A. A ticket paid once, with later order mails, is no subscription.
    @Test func festivalTicketWithOrderMailsIsNotASubscription() {
        let sender = "Sonar Fest <tickets@sonarfest.example>"
        // A payment-deadline mail: its due date a week later is a deadline, not a billing period.
        let evidence = [Fixture.mail("a0", "2026-07-01", from: sender, product: "Festival ticket", next: "2026-07-08"),
                        Fixture.mail("a1", "2026-07-02", .other, from: sender),
                        Fixture.mail("a2", "2026-10-01", .other, from: sender)]
        let result = build(evidence)
        #expect(result.candidates.isEmpty)
        #expect(result.dismissed.count == 1 && [.oneOff, .noBillingEvidence].contains(result.dismissed.first!.reason))
    }

    // Round 5b, B. Several mails about one purchase within a few days are one purchase.
    @Test func mailsAboutOnePurchaseAreOnePurchase() throws {
        let seller = "Biglietteria Aurora <ordini@biglietteriaaurora.example>"
        let evidence = [Fixture.mail("b0", "2026-09-10", from: seller, product: "service fee", amount: "3.04", cycle: .yearly),
                        Fixture.mail("b1", "2026-09-11", from: seller, product: "ticket"),
                        Fixture.mail("b2", "2026-09-11", .authorization, from: paypal, name: "Biglietteria Aurora Srl", amount: "53.00")]
        let result = build(evidence)
        #expect(result.candidates.isEmpty && result.dismissed.map(\.reason) == [.oneOff])

        // Mirror: one priced yearly receipt and its PayPal payment of the same amount stay a review candidate.
        let host = "Dominio Lieve <billing@dominiolieve.example>"
        let receipt = [Fixture.mail("r0", "2026-09-10", from: host, product: "Domain renewal", amount: "12.00", cycle: .yearly),
                       Fixture.mail("r1", "2026-09-10", from: paypal, name: "Dominio Lieve", amount: "12.00")]
        let kept = try #require(build(receipt).candidates.first)
        #expect(kept.confidence == .review && kept.price == 12 && kept.cycle == .yearly)
        // Mirror: an amountless monthly series is still offered.
        let series = (0..<4).map { Fixture.mail("u\($0)", Fixture.shift("2026-08-03", months: $0), from: seller, certainty: .inferred) }
        #expect(build(series).candidates.first?.cycle == .monthly)
    }

    // Round 5b, C. Restated purchases and amountless confirmations collapse into one payment each.
    @Test func restatedYearlyPaymentsCollapse() throws {
        let sender = "Scudo Polizze <polizze@scudopolizze.example>"
        var evidence = [
            Fixture.mail("c-24a", "2024-06-29", from: sender, amount: "351.45", cycle: .yearly),
            Fixture.mail("c-24b", "2024-07-04", from: sender, amount: "351.45", cycle: .yearly),
            Fixture.mail("c-25a", "2025-06-21", from: sender),
            Fixture.mail("c-25b", "2025-06-26", from: sender, amount: "369.04", cycle: .yearly),
            Fixture.mail("c-26", "2026-06-23", from: sender),
        ]
        for date in ["2026-05-21", "2026-05-26", "2026-05-31", "2026-06-05", "2026-06-10", "2026-06-15", "2026-06-21"] {
            evidence.append(Fixture.mail("c-q\(date)", date, .upcomingCharge, from: sender, amount: "459.74", cycle: .yearly, next: "2026-06-29"))
        }
        evidence += (0..<6).map { Fixture.mail("c-o\($0)", Fixture.shift("2026-01-15", months: 2 * $0), .other, from: sender) }
        let result = build(evidence)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.status == .active && candidate.cycle == .yearly && candidate.price == Decimal(string: "459.74"))
        #expect(candidate.confidence >= .likely)
        let next = try #require(candidate.nextCharge)
        #expect(next >= Fixture.day("2027-06-15") && next <= Fixture.day("2027-07-05"))
        #expect(candidate.priceTimeline.map(\.price) == ["351.45", "369.04", "459.74"].map { Decimal(string: $0)! })
        #expect(candidate.basis.hasPrefix("Three yearly payments, 459.74 EUR since"))

        // Genuinely separate payments stay apart: two amounts three days apart, and a weekly series.
        let shop = "Bottega Nove <cassa@bottega9.example>"
        let two = build([Fixture.mail("x", "2026-11-02", from: shop, amount: "12.00"), Fixture.mail("y", "2026-11-05", from: shop, amount: "19.00")])
        #expect(two.dismissed.first?.basis.contains("12.00 EUR, 19.00 EUR") == true)
        let weekly = Fixture.series("w", from: "2026-10-20", count: 6, days: 7, sender: shop)
        #expect(build(weekly).candidates.first?.cycle == .weekly)
    }

    // Round 5c, D. A renewal described twice on one day is one consistent purchase.
    @Test func renewalDescribedTwiceStaysForReview() throws {
        let registrar = "Nomi Rapidi <billing@nomirapidi.example>"
        let evidence = [Fixture.mail("d0", "2026-08-14", from: registrar, product: "domain"),
                        Fixture.mail("d1", "2026-08-14", from: registrar, product: "Domain Renewal", amount: "66.86", currency: "USD", cycle: .yearly)]
        let candidate = try #require(build(evidence).candidates.first)
        #expect(candidate.confidence == .review && candidate.cycle == .yearly)
        #expect(candidate.price == Decimal(string: "66.86") && candidate.currency == "USD")
        #expect(candidate.nextCharge == Fixture.day("2027-08-14"))

        // Shape B without its authorisation is still one purchase: the products share no word.
        let seller = "Biglietteria Aurora <ordini@biglietteriaaurora.example>"
        let ticket = [Fixture.mail("b0", "2026-09-10", from: seller, product: "service fee", amount: "3.04", cycle: .yearly),
                      Fixture.mail("b1", "2026-09-11", from: seller, product: "ticket")]
        #expect(build(ticket).candidates.isEmpty && build(ticket).dismissed.map(\.reason) == [.oneOff])
        // A charge of a different amount in the window contradicts too.
        let fees = [Fixture.mail("f0", "2026-09-10", from: seller, product: "ticket", amount: "3.04", cycle: .yearly),
                    Fixture.mail("f1", "2026-09-12", from: seller, product: "ticket", amount: "53.00")]
        #expect(build(fees).candidates.isEmpty)
    }

    // Round 6, E. Billing mail after a cancellation contradicts it.
    @Test func renewalNoticeAfterCancellationKeepsTheSubscription() throws {
        let sender = "Mattino Breve <abbonamenti@mattinobreve.example>"
        let evidence = [
            Fixture.mail("e1", "2025-12-01", .upcomingCharge, from: sender, next: "2025-12-15"),
            Fixture.mail("o1", "2026-02-10", .other, from: sender),
            Fixture.mail("o2", "2026-04-15", .other, from: sender),
            Fixture.mail("c", "2026-04-26", .cancelled, from: sender),
            Fixture.mail("e2", "2026-12-01", .upcomingCharge, from: sender, next: "2026-12-15"),
        ]
        let result = build(evidence)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.status == .active && candidate.confidence == .review && candidate.cycle == .yearly && candidate.price == nil)
        #expect(candidate.nextCharge == Fixture.day("2026-12-15"))
        #expect(candidate.basis.contains("a cancellation mail of 26 Apr 2026 is contradicted by the billing notice of 1 Dec 2026"))
        #expect(!candidate.basis.contains("payment was on"))

        // Followed only by other mail, a cancellation still ends it, and a notice's due date is no payment.
        let ended = build(Array(evidence.dropLast()))
        #expect(ended.candidates.isEmpty && ended.dismissed.map(\.reason) == [.ended])
        #expect(ended.dismissed.first?.basis == "Cancelled on 26 Apr 2026; the last billing notice was due on 15 Dec 2025.")
        // A notice mailed before the cancellation, for a charge due after it, does not revive it.
        let trial = [Fixture.mail("s", "2026-10-12", .started, from: sender, amount: "6.99", cycle: .monthly),
                     Fixture.mail("n", "2026-10-19", .upcomingCharge, from: sender, amount: "6.99", next: "2026-10-26"),
                     Fixture.mail("x", "2026-10-26", .cancelled, from: sender)]
        #expect(build(trial).candidates.isEmpty && build(trial).dismissed.map(\.reason) == [.ended])
        // A charge after a cancellation with access to a future date and nothing else: still cancelled with access.
        let paid = [Fixture.mail("p", "2026-11-10", from: sender, amount: "9.99", cycle: .monthly),
                    Fixture.mail("y", "2026-11-20", .cancelled, from: sender, access: "2026-12-10")]
        #expect(build(paid).candidates.first?.status == .cancelledWithAccess)

        // Round 6b: a charge after the cancellation means payments resumed; no review cap, no clause.
        let host = "Nido Host <fatture@nidohost.example>"
        let resumed = [
            Fixture.mail("h1", "2025-02-26", from: paypal, name: "Nido Host", amount: "18.29"),
            Fixture.mail("hc", "2025-11-06", .cancelled, from: host, product: "pay-tv"),
            Fixture.mail("hn1", "2026-02-05", .upcomingCharge, from: host, amount: "18.29", next: "2026-02-26"),
            Fixture.mail("hn2", "2026-02-12", .upcomingCharge, from: host, amount: "18.29", next: "2026-02-26"),
            Fixture.mail("h2", "2026-02-26", from: host, amount: "18.29"),
            Fixture.mail("hn3", "2026-11-20", .upcomingCharge, from: host, amount: "18.29", next: "2027-02-26"),
        ]
        let running = try #require(build(resumed).candidates.first)
        #expect(build(resumed).candidates.count == 1 && build(resumed).dismissed.isEmpty)
        #expect(running.status == .active && running.confidence == .likely && running.cycle == .yearly && running.price == Decimal(string: "18.29"))
        #expect(running.basis.hasPrefix("Two yearly payments") && !running.basis.contains("contradicted"))
    }

    // 7. The sender's name beats a third party named on one item.
    @Test func senderNameBeatsAThirdPartyOnOneItem() {
        let sender = "Politecnico Nord <noreply@polinord.example>"
        let evidence = [Fixture.mail("p1", "2026-09-10", from: sender, name: "Teatro Civico", amount: "45.00"),
                        Fixture.mail("p2", "2026-10-10", from: sender, name: "Politecnico Nord", amount: "45.00"),
                        Fixture.mail("p3", "2026-11-10", from: sender, amount: "45.00")]
        let names = { (result: LedgerResult) in result.candidates.map(\.merchant.name) + result.dismissed.map(\.merchant.name) }
        #expect(names(build(evidence)) == ["Politecnico Nord"])
        #expect(names(build([evidence[0]])) == ["Politecnico Nord"])
    }
}

/// Merchant-level shapes from a second mailbox, shared by the unit tests and the corpus.
enum LedgerSecondMailboxShapes {
    /// A utility billed monthly at varying amounts: amountless debit notices, a gap, then issued bills.
    static func utility(_ p: String) -> [MailEvidence] {
        let sender = "Luce Chiara <bollette@lucechiara.example>"
        var items = [MailEvidence]()
        let jitter = [0, -1, 1, 0, -2, 0, 1, -1, 0, -2, -1, 0, -3, -2, -4, -3, -5, -6]
        let stated: Set<Int> = [0, 3, 7, 11, 16]
        for index in jitter.indices where ![5, 9, 14].contains(index) {
            let date = Fixture.shift("2023-12-16", months: index, days: jitter[index])
            items.append(Fixture.mail(p + "debit\(index)", date, from: sender, next: stated.contains(index) ? Fixture.shift(date, days: 2) : nil,
                                      certainty: stated.contains(index) ? .stated : .inferred))
        }
        let issued = [0, 2, -3, 1, -2, 3, 0, -1, 2, -4, 1, -2, -4]
        let amounts = [0: "30.00", 3: "40.00", 6: "37.00", 9: "39.00", 12: "30.00"]
        for index in issued.indices {
            let date = Fixture.shift("2025-11-21", months: index, days: issued[index])
            let amount = amounts[index]
            items.append(Fixture.mail(p + "bill\(index)", date, .upcomingCharge, from: sender, amount: amount,
                                      cycle: amount == nil ? nil : .monthly, next: amount == nil ? nil : Fixture.shift(date, days: 14),
                                      certainty: amount == nil ? .inferred : .stated))
        }
        items.append(Fixture.mail(p + "terms", "2026-02-26", .upcomingCharge, from: sender, next: "2026-06-30"))
        items += (0..<12).map { Fixture.mail(p + "promo\($0)", Fixture.shift("2025-12-05", months: $0), .other, from: sender) }
        return items
    }

    /// A big retailer: a yearly membership, an add-on that expired, and order mails.
    static func retailer(_ p: String) -> [MailEvidence] {
        let sender = "Grande Bazar <avvisi@grandebazar.example>"
        let orders = "Grande Bazar <ordini@grandebazar.example>"
        var items = [
            Fixture.mail(p + "renew", "2025-12-10", .upcomingCharge, from: sender, product: "Club membership", cycle: .yearly, next: "2026-01-09"),
            Fixture.mail(p + "addon", "2026-03-07", .ended, from: sender, product: "Audio Unlimited"),
            Fixture.mail(p + "fail1", "2025-11-04", .paymentFailed, from: orders, amount: "12.40"),
            Fixture.mail(p + "fail2", "2025-11-09", .paymentFailed, from: orders, amount: "7.99"),
            Fixture.mail(p + "fail3", "2025-11-18", .paymentFailed, from: orders, amount: "23.10"),
            Fixture.mail(p + "oc1", "2025-11-12", .cancelled, from: orders, product: "Order no. 406-1234567-1234567"),
            Fixture.mail(p + "oc2", "2025-11-20", .cancelled, from: orders, product: "Order no. 406-7654321-7654321"),
            Fixture.mail(p + "oc3", "2026-11-28", .cancelled, from: orders),
        ]
        items += (0..<10).map { Fixture.mail(p + "promo\($0)", Fixture.shift("2026-01-15", months: $0), .other, from: sender) }
        return items
    }
}

enum LedgerReplayShapes {
    /// A retailer seen through several sender domains: a yearly membership notice from a sender
    /// named after the membership, a music add-on that ended (its own domain), one wallet payment
    /// with no product, and many promotions.
    static func bigRetailer(_ p: String) -> [MailEvidence] {
        let store = "<news@mercatoampio.example>"
        let music = "<noreply@mercatoampiomusic.example>"
        let wallet = "<noreply@mercatoampio-pay.example>"
        var items = [
            Fixture.mail(p + "renew", "2025-12-10", .upcomingCharge, from: store, name: "Mercato Ampio Prime", product: "Prime",
                         cycle: .yearly, next: "2026-01-09"),
            Fixture.mail(p + "music", "2026-03-07", .ended, from: music, product: "Mercato Ampio Music Unlimited"),
            Fixture.mail(p + "wallet", "2025-11-04", from: wallet, amount: "29.00"),
            Fixture.mail(p + "wallet-news", "2026-02-02", .other, from: wallet),
        ]
        items += (0..<20).map { Fixture.mail(p + "promo\($0)", Fixture.shift("2025-10-03", days: 21 * $0), .other, from: store) }
        // Store mail signed by the music service and the wallet merges their domains into the merchant.
        items += [Fixture.mail(p + "store-music", "2026-01-20", .other, from: store, name: "Mercato Ampio Music"),
                  Fixture.mail(p + "store-pay", "2026-04-11", .other, from: store, name: "Mercato Ampio Pay")]
        items += (0..<7).map { Fixture.mail(p + "music-news\($0)", Fixture.shift("2025-12-20", months: $0), .other, from: music) }
        return items
    }

    /// An insurer's renewal notice settled by an amountless "policy issued" mail. With
    /// `earlier`, the notice states no cycle and last year's payment sits a year before its due date.
    static func renewal(_ p: String, earlier: Bool = false) -> [MailEvidence] {
        let sender = "Assicura Sole <polizze@assicurasole.example>"
        var items = [
            Fixture.mail(p + "notice", "2026-06-16", .upcomingCharge, from: sender, product: "Polizza casa", amount: "349.89",
                         cycle: earlier ? nil : .yearly, next: "2026-07-20"),
            Fixture.mail(p + "issued", "2026-07-14", from: sender),
            Fixture.mail(p + "feedback1", "2026-07-16", .other, from: sender),
            Fixture.mail(p + "feedback2", "2026-07-19", .other, from: sender),
        ]
        if earlier { items.append(Fixture.mail(p + "last-year", "2025-07-18", from: sender, amount: "331.50")) }
        return items
    }

    /// A policy's documents: a contract start with no price or cycle.
    static func policyStart(_ p: String, on date: String = "2026-08-25") -> [MailEvidence] {
        let sender = "Copertura Chiara <documenti@coperturachiara.example>"
        return [Fixture.mail(p + "start", date, .started, from: sender, subscription: "CC-4471902"),
                Fixture.mail(p + "welcome", date, .other, from: sender)]
    }
}

struct LedgerReplayShapeTests {
    private let asOf = Fixture.day("2026-12-03")
    private func build(_ evidence: [MailEvidence]) -> LedgerResult { SubscriptionLedger.build(from: evidence, asOf: asOf) }

    // H. A membership is not ended by an add-on whose product shares no word with it, however
    // the merchant's identities merge and whatever product-less payments sit beside it.
    @Test func addOnEndDoesNotEndTheMembershipAcrossIdentities() throws {
        let result = build(LedgerReplayShapes.bigRetailer(""))
        #expect(result.candidates.count == 1)
        let membership = try #require(result.candidates.first)
        #expect(membership.status == .active && membership.confidence == .review && membership.cycle == .yearly && membership.price == nil)
        #expect(membership.nextCharge == Fixture.day("2027-01-09"))
        #expect(!membership.evidence.contains { $0.messageID == "music" })
        let ended = result.dismissed.filter { $0.evidence.contains { $0.messageID == "music" } }
        #expect(ended.count == 1 && ended.first?.reason == .ended)
        #expect(!result.dismissed.contains { $0.reason == .ended && $0.evidence.contains { $0.messageID == "renew" } })
        let wallet = result.dismissed.filter { $0.evidence.contains { $0.messageID == "wallet" } }
        #expect(wallet.allSatisfy { $0.reason == .oneOff })
    }

    // I. A notice's amount and stated cycle belong to the amountless charge that settles it.
    @Test func renewalSettledByAnAmountlessChargeIsKept() throws {
        let result = build(LedgerReplayShapes.renewal(""))
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.status == .active && candidate.confidence == .review && candidate.cycle == .yearly)
        #expect(candidate.price == Decimal(string: "349.89"))
        #expect(candidate.basis.hasPrefix("One yearly renewal of 349.89 EUR paid on 14 Jul 2026"))
        #expect(candidate.nextCharge == Fixture.day("2027-07-20"))

        // No stated cycle, but the due date falls a year after last year's payment.
        let yearAgo = build(LedgerReplayShapes.renewal("", earlier: true))
        #expect(yearAgo.candidates.count == 1 && yearAgo.dismissed.isEmpty)
        let kept = try #require(yearAgo.candidates.first)
        #expect(kept.status == .active && kept.confidence == .review && kept.cycle == .yearly && kept.price == Decimal(string: "349.89"))
        #expect(kept.nextCharge == Fixture.day("2027-07-20"))
    }

    // J. A recent contract start is offered for review even with no price or cycle.
    @Test func recentBareStartIsOfferedForReview() throws {
        let result = build(LedgerReplayShapes.policyStart(""))
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.status == .active && candidate.confidence == .review && candidate.price == nil && candidate.cycle == nil)
        #expect(candidate.basis.hasPrefix("A contract started on 25 Aug 2026"))
        #expect(candidate.basis.contains("the price and billing interval are unknown"))

        // Twenty months old with nothing after: still dismissed.
        let sender = "Copertura Chiara <documenti@coperturachiara.example>"
        let old = build((0..<3).map { Fixture.mail("s\($0)", "2025-04-03", .started, from: sender, subscription: "CC-\($0)") })
        #expect(old.candidates.isEmpty && old.dismissed.map(\.reason) == [.noBillingEvidence])
    }
}

struct LedgerSecondMailboxTests {
    private func build(_ evidence: [MailEvidence]) -> LedgerResult { SubscriptionLedger.build(from: evidence, asOf: Fixture.asOf) }

    // F. Regular timing with varying amounts is a variable bill, not usage.
    @Test func variableMonthlyBillIsNotUsage() throws {
        let result = build(LedgerSecondMailboxShapes.utility(""))
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.status == .active && candidate.cycle == .monthly && candidate.priceVaries)
        #expect(candidate.price == Decimal(string: "30.00") && candidate.confidence == .likely)
        #expect(candidate.basis.contains("of varying amounts, 30.00–40.00 EUR, the latest 30.00 EUR"))
        let next = try #require(candidate.nextCharge)
        #expect(next >= Fixture.day("2026-12-25") && next <= Fixture.day("2027-01-08"))
    }

    // G. Lifecycle mail about one product, or about single orders, does not end another subscription.
    @Test func otherProductsAndOrdersDoNotEndAMembership() throws {
        let result = build(LedgerSecondMailboxShapes.retailer(""))
        #expect(result.candidates.count == 1)
        let membership = try #require(result.candidates.first)
        #expect(membership.status == .active && membership.confidence == .review && membership.cycle == .yearly && membership.price == nil)
        #expect(membership.nextCharge == Fixture.day("2027-01-09"))
        #expect(!membership.evidence.contains { $0.messageID == "addon" })
        #expect(result.dismissed.count == 1 && result.dismissed.first?.reason == .ended)
        #expect(result.dismissed.first?.evidence.map(\.messageID) == ["addon"])

        // Single-product merchants keep the existing behaviour.
        let sender = "Lexa Pro <billing@lexapro.example>"
        let paid = Fixture.mail("p", "2025-12-10", from: sender, product: "Lexa Pro Writer", amount: "89.99", cycle: .yearly)
        let unnamed = build([paid, Fixture.mail("c", "2026-11-20", .cancelled, from: sender)])
        #expect(unnamed.candidates.first?.status == .cancelledWithAccess)
        let same = build([paid, Fixture.mail("c", "2026-11-20", .cancelled, from: sender, product: "Writer", access: "2026-11-25")])
        #expect(same.candidates.isEmpty && same.dismissed.map(\.reason) == [.ended])
        let trial = build([Fixture.mail("s", "2026-10-12", .started, from: sender, product: "Writer", cycle: .monthly),
                           Fixture.mail("x", "2026-10-26", .cancelled, from: sender)])
        #expect(trial.candidates.isEmpty && trial.dismissed.map(\.reason) == [.ended])
    }
}

enum LedgerTwoSupplyShapes {
    private static func mail(_ id: String, _ date: String, _ kind: MailEvidence.Kind, from sender: String, subject: String,
                             product: String? = nil, amount: String? = nil, cycle: BillingCycle? = nil, next: String? = nil,
                             certainty: MailEvidence.Certainty = .stated) -> MailEvidence {
        var item = Fixture.mail(id, date, kind, from: sender, product: product, amount: amount, cycle: cycle, next: next, certainty: certainty)
        item.subject = subject
        return item
    }

    /// One energy supplier billing two supplies on one account: an older payment-confirmation
    /// series that covers both, then two interleaved "bill issued" series (electricity monthly,
    /// gas monthly in winter and every other month in summer), reading reminders, a renewal
    /// proposal and promotions. Only some mails were opened; the rest are inferred from their subject.
    static func twoSupplies(_ p: String) -> [MailEvidence] {
        let sender = "Fiammablu Energia <bollette@fiammablu.example>"
        var items = [MailEvidence]()
        let paid = ["2023-12-16", "2024-01-13", "2024-01-29", "2024-02-27", "2024-04-06", "2024-05-11", "2024-06-09", "2024-07-13",
                    "2024-08-10", "2024-09-14", "2024-10-12", "2024-11-10", "2024-12-14", "2024-12-29", "2025-01-11", "2025-02-12",
                    "2025-04-09", "2025-04-28"]
        let opened: [Int: (String, String?)] = [0: ("118.00", nil), 3: ("42.00", "Electricity bill"), 6: ("49.00", "Natural gas"),
                                                9: ("45.00", "Electricity bill"), 15: ("487.00", nil)]
        for (index, date) in paid.enumerated() {
            let open = opened[index]
            items.append(mail(p + "paid\(index)", date, .charge, from: sender, subject: "We took care of it this month",
                              product: open?.1, amount: open?.0, certainty: open == nil ? .inferred : .stated))
        }
        let power = [21, 19, 23, 20, 24, 22, 19, 21, 23, 20, 22, 24, 21]
        let powerAmounts = [0: "40.00", 3: "40.00", 6: "62.00", 9: "48.00", 12: "48.00"]
        for (index, day) in power.enumerated() {
            let date = Fixture.shift("2025-11-01", months: index, days: day - 1)
            let amount = powerAmounts[index]
            items.append(mail(p + "power\(index)", date, .upcomingCharge, from: sender, subject: "Your electricity bill \(index + 1)/2026 is ready",
                              product: amount == nil ? nil : "Electricity", amount: amount, cycle: amount == nil ? nil : .monthly,
                              next: amount == nil ? nil : Fixture.shift(date, days: 20), certainty: amount == nil ? .inferred : .stated))
        }
        let gas = ["2025-11-26", "2025-12-27", "2026-02-25", "2026-03-26", "2026-05-27", "2026-06-25", "2026-08-26", "2026-09-28", "2026-11-26"]
        let gasAmounts: [Int: (String, BillingCycle?)] = [0: ("41.00", .monthly), 1: ("113.00", nil), 2: ("232.00", .monthly),
                                                          3: ("186.00", nil), 8: ("61.00", .monthly)]
        for (index, date) in gas.enumerated() {
            let stated = gasAmounts[index]
            items.append(mail(p + "gas\(index)", date, .upcomingCharge, from: sender, subject: "Your gas bill is ready",
                              product: stated == nil ? nil : "Gas", amount: stated?.0, cycle: stated?.1,
                              next: stated == nil ? nil : Fixture.shift(date, days: 20), certainty: stated == nil ? .inferred : .stated))
        }
        for (index, date) in ["2026-01-10", "2026-02-10", "2026-03-10"].enumerated() {
            items.append(mail(p + "reading\(index)", date, .upcomingCharge, from: sender, subject: "Send us your gas meter reading"))
        }
        items.append(mail(p + "renewal", "2026-07-15", .upcomingCharge, from: sender, subject: "Renewal proposal with changed conditions"))
        items += (0..<10).map { mail(p + "promo\($0)", Fixture.shift("2026-01-05", months: $0), .other, from: sender, subject: "Offers for you") }
        return items
    }

    /// Pay-per-use with two services, each a repeating subject series with inferred siblings, at
    /// irregular dates and amounts and no stated cycle: usage, whatever the series look like.
    static func twoServicesPayPerUse(_ p: String) -> [MailEvidence] {
        let sender = "Lampo Mobilità <ricevute@lampomobilita.example>"
        var items = [MailEvidence]()
        for (service, subject, start, steps) in [("Ride", "Your ride receipt", "2025-12-02", [9, 3, 26, 14, 2, 31, 11, 19, 5, 23, 8, 37, 4, 16]),
                                                  ("Delivery", "Your delivery receipt", "2025-12-06", [17, 6, 29, 12, 3, 40, 9, 21, 15, 7, 33, 10])] {
            var offset = 0
            for (index, step) in steps.enumerated() {
                offset += step
                let open = index % 3 == 0
                items.append(mail(p + "\(service)\(index)", Fixture.shift(start, days: offset), .charge, from: sender, subject: subject,
                                  product: open ? service : nil, amount: open ? ["12.40", "7.90", "23.10", "18.60", "9.30"][index % 5] : nil,
                                  certainty: open ? .stated : .inferred))
            }
        }
        return items
    }
}

struct LedgerTwoSupplyTests {
    private let asOf = Fixture.day("2026-12-03")
    private func build(_ evidence: [MailEvidence]) -> LedgerResult { SubscriptionLedger.build(from: evidence, asOf: asOf) }

    // Two supplies on one account: each series is judged on its own cadence.
    @Test func twoSuppliesAreVariableMonthlyBills() throws {
        let result = build(LedgerTwoSupplyShapes.twoSupplies(""))
        #expect(!result.dismissed.contains { $0.reason == .usage })
        #expect(result.candidates.count == 2)
        // The older confirmations cover both supplies: listed with both suggestions, never dismissed.
        #expect(result.dismissed.isEmpty)
        #expect(result.candidates.allSatisfy { candidate in candidate.evidence.contains { $0.messageID == "paid17" } })
        let power = try #require(result.candidates.first { $0.evidence.contains { $0.messageID == "power12" } })
        #expect(power.status == .active && power.cycle == .monthly && power.priceVaries && power.price == Decimal(string: "48.00"))
        #expect(power.confidence == .likely || power.confidence == .review)
        #expect(power.basis.contains("of varying amounts, 40.00–62.00 EUR, the latest 48.00 EUR"))
        #expect(!power.evidence.contains { $0.messageID.hasPrefix("gas") })
        let next = try #require(power.nextCharge)
        #expect(next >= Fixture.day("2026-12-05") && next <= Fixture.day("2026-12-20"))
        let gas = try #require(result.candidates.first { $0.evidence.contains { $0.messageID == "gas8" } })
        #expect(gas.status == .active && gas.cycle == .monthly && gas.priceVaries && gas.price == Decimal(string: "61.00"))
        #expect(gas.confidence == .likely || gas.confidence == .review)
        #expect(gas.basis.contains("of varying amounts, 41.00–232.00 EUR"))
        #expect(!gas.evidence.contains { $0.messageID.hasPrefix("power") })

        // The reading reminders are not needed for the result.
        let without = build(LedgerTwoSupplyShapes.twoSupplies("").filter { !$0.messageID.hasPrefix("reading") })
        #expect(without.candidates.count == 2 && !without.dismissed.contains { $0.reason == .usage })
    }

    // Counter-case: repeating subject series per service, but irregular and with no stated cycle.
    @Test func twoPayPerUseServicesStayUsage() {
        let result = build(LedgerTwoSupplyShapes.twoServicesPayPerUse(""))
        #expect(result.candidates.isEmpty)
        #expect(result.dismissed.map(\.reason) == [.usage])
    }
}

enum LedgerFullSizeShapes {
    private static func mail(_ id: String, _ date: String, _ kind: MailEvidence.Kind, from sender: String, subject: String,
                             product: String? = nil, amount: String? = nil, cycle: BillingCycle? = nil, next: String? = nil,
                             certainty: MailEvidence.Certainty = .stated) -> MailEvidence {
        var item = Fixture.mail(id, date, kind, from: sender, product: product, amount: amount, cycle: cycle, next: next, certainty: certainty)
        item.subject = subject
        return item
    }

    /// Two supplies on one account, full size: an older era of payment confirmations (one subject,
    /// few opened, products unstable), seven quiet months, then bill notices: electricity monthly
    /// (mostly unread, one opened without a product, due dates drifting from 3 weeks to 12 days
    /// after issue), gas every one to four months, meter-reading reminders, a renewal proposal.
    static func twoSupplies(_ p: String, reminders: Bool = true) -> [MailEvidence] {
        let sender = "Brezza Energia <bollette@brezzaenergia.example>"
        let paid = "This month too, we took care of everything"
        var items = [mail(p + "paid-a", "2023-12-18", .charge, from: sender, subject: paid, amount: "130.00", next: "2023-12-20"),
                     mail(p + "paid-b", "2023-12-18", .charge, from: sender, subject: paid, certainty: .inferred)]
        for date in ["2024-01-15", "2024-01-31", "2024-02-29", "2024-04-08", "2024-05-13", "2024-06-11", "2024-08-12", "2024-09-16",
                     "2024-10-14", "2024-11-12", "2024-12-16", "2024-12-31", "2025-01-13"] {
            items.append(mail(p + "paid-\(date)", date, .charge, from: sender, subject: paid, certainty: .inferred))
        }
        for (date, amount, product) in [("2024-07-15", "46.00", "Electricity bill"), ("2025-02-14", "54.00", "Electricity bill"),
                                        ("2025-04-11", "50.00", "Electricity bill"), ("2025-04-30", "536.00", "Natural gas")] {
            items.append(mail(p + "paid-\(date)", date, .charge, from: sender, subject: paid, product: product, amount: amount,
                              next: Fixture.shift(date, days: 2)))
        }
        let power = "Bill issued: Electricity"
        for (date, amount, next, product) in [("2025-11-26", "44.00", "2025-12-17", "electricity"), ("2026-04-22", "44.00", "2026-05-13", "electricity"),
                                              ("2026-09-20", "68.00", "2026-10-02", nil), ("2026-10-21", "53.00", "2026-11-02", "electricity"),
                                              ("2026-11-22", "53.00", "2026-12-02", "electricity")] {
            items.append(mail(p + "power-\(date)", date, .upcomingCharge, from: sender, subject: power, product: product, amount: amount,
                              cycle: .monthly, next: next))
        }
        for date in ["2025-12-21", "2026-01-23", "2026-02-21", "2026-03-21", "2026-05-23", "2026-06-22", "2026-07-22", "2026-08-26"] {
            items.append(mail(p + "power-\(date)", date, .upcomingCharge, from: sender, subject: power, certainty: .inferred))
        }
        for (date, amount, next, cycle) in [("2025-11-19", "45.00", "2025-12-11", BillingCycle.monthly), ("2025-12-17", "67.00", "2026-01-09", .monthly),
                                            ("2026-01-18", "124.00", "2026-02-11", .monthly), ("2026-04-09", "255.00", "2026-05-02", nil),
                                            ("2026-08-07", "205.00", "2026-09-02", nil)] {
            items.append(mail(p + "gas-\(date)", date, .upcomingCharge, from: sender, subject: "Bill issued: Gas", product: "gas", amount: amount,
                              cycle: cycle, next: next))
        }
        if reminders {
            for date in ["2025-11-27", "2025-12-27", "2026-02-27"] {
                items.append(mail(p + "reading-\(date)", date, .upcomingCharge, from: sender, subject: "Send us the gas meter reading for your supply",
                                  next: Fixture.shift(date, days: 2)))
            }
        }
        items.append(mail(p + "renewal", "2026-07-30", .upcomingCharge, from: sender, subject: "Renewal proposal with changed conditions", next: "2026-11-02"))
        for (index, date) in ["2025-11-10", "2025-11-21", "2025-11-24", "2026-01-19", "2026-01-26", "2026-01-29", "2026-04-13", "2026-06-08",
                              "2026-07-10", "2026-08-28"].enumerated() {
            items.append(mail(p + "promo\(index)", date, .other, from: sender, subject: "An offer for your home, number \(index + 1)"))
        }
        return items
    }

    /// A fixed-line telecom whose price went 28.50, 36.10, then 33.40 for the latest three bills
    /// (the last not yet due), with unread monthly bills in between and an earlier authorisation.
    static func settledTelecom(_ p: String) -> [MailEvidence] {
        let sender = "Filonet <fatture@filonet.example>"
        var items = [mail(p + "auth", "2025-10-26", .authorization, from: sender, subject: "FILONET SPA: 55,00 EUR", amount: "55.00")]
        for (date, amount, next, product) in [("2025-11-30", "28.50", "2025-12-08", "Filonet Fibre Home"), ("2026-04-29", "36.10", nil, "Filonet Fibre Home"),
                                              ("2026-09-24", "33.40", "2026-10-10", nil), ("2026-10-30", "33.40", "2026-11-11", nil),
                                              ("2026-11-29", "33.40", "2026-12-11", nil)] {
            items.append(mail(p + "bill-\(date)", date, .upcomingCharge, from: sender, subject: "Filonet landline bill", product: product,
                              amount: amount, cycle: .monthly, next: next))
        }
        for date in ["2026-01-09", "2026-01-31", "2026-03-04", "2026-03-30", "2026-05-30", "2026-06-25", "2026-07-30", "2026-09-01"] {
            items.append(mail(p + "bill-\(date)", date, .upcomingCharge, from: sender, subject: "Filonet landline bill", certainty: .inferred))
        }
        return items
    }
}

struct LedgerFullSizeShapeTests {
    private let asOf = Fixture.day("2026-12-03")
    private func build(_ evidence: [MailEvidence]) -> LedgerResult { SubscriptionLedger.build(from: evidence, asOf: asOf) }

    // One regular supply beside an irregular one: the regular supply is the candidate, the other
    // supply's bills are listed with it unpriced, and the account is never "usage".
    @Test func regularSupplyBesideAnIrregularOneIsKept() throws {
        for evidence in [LedgerFullSizeShapes.twoSupplies(""), LedgerFullSizeShapes.twoSupplies("", reminders: false)] {
            let result = build(evidence)
            #expect(!result.dismissed.contains { $0.reason == .usage })
            #expect(result.candidates.count == 1)
            let power = try #require(result.candidates.first)
            #expect(power.status == .active && power.cycle == .monthly && power.priceVaries && power.price == Decimal(string: "53.00"))
            #expect(power.confidence == .likely || power.confidence == .review)
            #expect(power.basis.contains("of varying amounts, 44.00–68.00 EUR, the latest 53.00 EUR"))
            #expect(power.basis.contains("bills for gas on the same account"))
            #expect(power.evidence.contains { $0.messageID == "gas-2026-08-07" })
            #expect(power.nextCharge == Fixture.day("2027-01-02"))
        }
    }

    // A price held for the latest three stated bills is fixed, whatever came before it.
    @Test func priceHeldForThreeBillsIsFixed() throws {
        let result = build(LedgerFullSizeShapes.settledTelecom(""))
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.cycle == .monthly && !candidate.priceVaries && candidate.price == Decimal(string: "33.40"))
        #expect(candidate.basis.contains("33.40 EUR since") && candidate.basis.contains("(36.10 EUR before)"))
    }
}

enum LedgerAccountShapes {
    private static func mail(_ id: String, _ date: String, _ kind: MailEvidence.Kind, from sender: String, subject: String,
                             amount: String? = nil, next: String? = nil, certainty: MailEvidence.Certainty = .stated) -> MailEvidence {
        var item = Fixture.mail(id, date, kind, from: sender, amount: amount, next: next, certainty: certainty)
        item.subject = subject
        return item
    }

    /// Two supplies billed together every month, two notices on the same day with fixed subjects,
    /// no product and no cycle stated, due 15 days later. One supply's amounts follow the season.
    static func unnamedSupplies(_ p: String) -> [MailEvidence] {
        let sender = "Raggio Servizi <bollette@raggioservizi.example>"
        let first = ["38.20", "41.00", "36.40", "44.00", "39.10", "37.80", "40.60", "42.30", "36.90", "38.70", "43.50", "39.90"]
        let second = ["160.00", "142.50", "118.30", "84.20", "41.60", "22.40", "19.10", "19.80", "26.70", "58.40", "97.20", "131.00"]
        let jitter = [0, 1, -1, 0, 2, 0, -1, 1, 0, -2, 1, 0]
        var items = [MailEvidence]()
        for month in 0..<12 {
            let date = Fixture.shift("2025-12-06", months: month, days: jitter[month])
            let due = Fixture.shift(date, days: 15)
            items.append(mail(p + "first\(month)", date, .upcomingCharge, from: sender, subject: "Your first supply bill", amount: first[month], next: due))
            items.append(mail(p + "second\(month)", date, .upcomingCharge, from: sender, subject: "Your second supply bill", amount: second[month], next: due))
        }
        return items
    }

    /// Pay-per-use: thirty receipts with one fixed subject at irregular gaps, amounts 6 to 34.
    static func rideReceipts(_ p: String) -> [MailEvidence] {
        let sender = "Sentiero Rapido <ricevute@sentierorapido.example>"
        let gaps = [3, 11, 1, 19, 6, 2, 27, 9, 4, 14, 1, 22, 7, 3, 16, 5, 30, 2, 8, 12, 1, 25, 4, 10, 6, 18, 2, 13, 7, 5]
        let amounts = ["6.40", "12.80", "33.90", "8.10", "19.50", "24.70", "7.30", "15.20", "29.60", "11.40"]
        var offset = 0
        return gaps.enumerated().map { index, gap in
            offset += gap
            return mail(p + "ride\(index)", Fixture.shift("2026-01-04", days: offset), .charge, from: sender, subject: "Your ride receipt",
                        amount: amounts[index % amounts.count])
        }
    }
}

struct LedgerAccountTests {
    private let asOf = Fixture.day("2026-12-03")
    private func build(_ evidence: [MailEvidence]) -> LedgerResult { SubscriptionLedger.build(from: evidence, asOf: asOf) }

    // A merchant with a suggestion has no "not a subscription" entries for its account-wide
    // older mail or its leftover notices: they are listed with the suggestion as history.
    @Test func accountLeftoversJoinTheSuggestion() throws {
        let result = build(LedgerFullSizeShapes.twoSupplies(""))
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let power = try #require(result.candidates.first)
        #expect(power.evidence.contains { $0.messageID == "paid-a" } && power.evidence.contains { $0.messageID == "renewal" })
        #expect(power.basis.contains("for the whole account are listed with it"))
        #expect(power.price == Decimal(string: "53.00") && power.priceVaries)

        // Two candidates: the account-wide mail names both supplies, so both list it.
        let two = build(LedgerTwoSupplyShapes.twoSupplies(""))
        #expect(two.candidates.count == 2 && two.dismissed.isEmpty)
        #expect(two.candidates.allSatisfy { candidate in candidate.evidence.contains { $0.messageID == "paid17" } })
    }

    // Two supplies with no product names: each fixed subject is a series of its own.
    @Test func unnamedSuppliesAreRecurringBills() throws {
        let result = build(LedgerAccountShapes.unnamedSupplies(""))
        #expect(!result.dismissed.contains { $0.reason == .usage })
        #expect(!result.candidates.isEmpty)
        #expect(result.candidates.allSatisfy { $0.cycle == .monthly && $0.status == .active })
        let first = try #require(result.candidates.first { $0.evidence.contains { $0.messageID == "first11" } })
        #expect(first.price == Decimal(string: "39.90") && !first.evidence.contains { $0.messageID.hasPrefix("second") })
    }

    // Counter-case: one fixed subject, irregular gaps, amounts 6 to 34 — usage.
    @Test func rideReceiptsStayUsage() {
        let result = build(LedgerAccountShapes.rideReceipts(""))
        #expect(result.candidates.isEmpty && result.dismissed.map(\.reason) == [.usage])
    }
}

struct LedgerPrefillTests {
    private let asOf = Fixture.day("2026-12-03")
    private func build(_ evidence: [MailEvidence]) -> LedgerResult { SubscriptionLedger.build(from: evidence, asOf: asOf) }
    private func day(_ iso: String) -> BillingDay { BillingDay(isoDate: iso)! }

    /// The next renewal the app computes from the prefill's anchor.
    private func scheduled(_ prefill: SubscriptionFormPrefill) -> BillingDay? {
        guard let anchor = prefill.anchorDate, let cycle = prefill.cycle else { return nil }
        let next = RenewalSchedule.nextPayment(anchor: anchor.startOfDay(in: Fixture.calendar), cycle: cycle, today: asOf, calendar: Fixture.calendar)
        return BillingDay(next, calendar: Fixture.calendar)
    }

    @Test func monthlyReceiptsWithAPriceChange() throws {
        let sender = "Nuvola Note <billing@nuvolanote.example>"
        let evidence = Fixture.series("n", from: "2026-05-15", count: 7, sender: sender, amounts: ["9.99", "9.99", "9.99", "9.99", "12.99", "12.99", "12.99"])
        let candidate = try #require(build(evidence).candidates.first)
        let prefill = candidate.prefill
        #expect(prefill.anchorDate == day("2026-05-15") && prefill.usesPurchaseEmailDate)
        #expect(candidate.firstCharge == Fixture.day("2026-05-15"))
        // The Add sheet Import opens is the plain sheet: the same date, with no note that it
        // was suggested from the purchase email.
        var plain = prefill
        plain.usesPurchaseEmailDate = false
        #expect(MailFinderPresentation.prefill(candidate) == plain)
        #expect(prefill.priceTimeline.map(\.price) == [Decimal(string: "9.99")!, Decimal(string: "12.99")!])
        #expect(prefill.priceTimeline.first?.effectiveFrom == prefill.anchorDate)
        #expect(prefill.nextRenewalDate == day("2026-12-15") && scheduled(prefill) == prefill.nextRenewalDate)
    }

    @Test func twoSupplyUtilityHasNoAnchor() throws {
        let candidate = try #require(build(LedgerFullSizeShapes.twoSupplies("")).candidates.first)
        #expect(candidate.priceVaries && candidate.prefill.anchorDate == nil && !candidate.prefill.usesPurchaseEmailDate)
        // The account's older confirmations are this relationship's first payments.
        #expect(candidate.firstCharge == Fixture.day("2023-12-18"))
    }

    @Test func yearlyContractWithOnePayment() throws {
        let sender = "Scudo Rete <billing@scudorete.example>"
        let candidate = try #require(build([Fixture.mail("y", "2026-03-01", from: sender, product: "Scudo Rete 1 year", amount: "89.00",
                                                         cycle: .yearly, next: "2027-03-01")]).candidates.first)
        let prefill = candidate.prefill
        #expect(prefill.anchorDate == day("2026-03-01") && prefill.usesPurchaseEmailDate && candidate.firstCharge == Fixture.day("2026-03-01"))
        #expect(prefill.priceTimeline.first?.effectiveFrom == day("2026-03-01"))
        #expect(prefill.nextRenewalDate == day("2027-03-01") && scheduled(prefill) == prefill.nextRenewalDate)
    }

    @Test func noticeOnlyCandidateHasNoPayment() throws {
        let sender = "Quieta Assicura <polizze@quietaassicura.example>"
        let candidate = try #require(build([Fixture.mail("n", "2026-11-20", .upcomingCharge, from: sender, amount: "12.00", cycle: .monthly,
                                                         next: "2026-12-20")]).candidates.first)
        #expect(candidate.firstCharge == nil && candidate.prefill.anchorDate == nil)
        #expect(candidate.prefill.nextRenewalDate == day("2026-12-20"))

        let template = Subscription(name: "", categoryID: UUID(), price: 0, currency: "EUR", cycle: .monthly)
        var draft = SubscriptionDraft(template, isNew: true, prefill: MailFinderPresentation.prefill(candidate),
                                      calendar: Fixture.calendar)
        #expect(!draft.hasAnchor)
        let start = try #require(PriceCardPresentation.trackingStart(draft))
        #expect(start == day("2026-12-20"))
        draft.anchorDate = start
        draft.hasAnchor = true
        #expect(PriceCardPresentation.trackingStart(draft) == nil)
        let saved = try #require(draft.subscription())
        #expect(saved.scheduleAnchors(calendar: Fixture.calendar) == [Fixture.day("2026-12-20")])
    }

    // First payment on the 3rd, then twelve on the 30th: track from the first on the 30th.
    @Test func billingDayMoved() throws {
        let sender = "Passo Lungo <billing@passolungo.example>"
        var evidence = [Fixture.mail("first", "2025-12-03", from: sender, amount: "15.00")]
        evidence += Fixture.series("m", from: "2025-12-30", count: 12, sender: sender, amount: "15.00")
        let candidate = try #require(build(evidence).candidates.first)
        let prefill = candidate.prefill
        #expect(candidate.firstCharge == Fixture.day("2025-12-03"))
        #expect(prefill.anchorDate == day("2025-12-30") && prefill.usesPurchaseEmailDate)
        #expect(prefill.priceTimeline.first?.effectiveFrom == prefill.anchorDate)
        let next = try #require(prefill.nextRenewalDate)
        let app = try #require(scheduled(prefill))
        #expect(abs(Fixture.calendar.dateComponents([.day], from: app.startOfDay(in: Fixture.calendar), to: next.startOfDay(in: Fixture.calendar)).day!) <= 3)
    }

    // Tier upgrade that also shifts the billing day by 5 days (e.g. iCloud+ 0.99 € on the 5th →
    // 2.99 € on the 10th): inside cadence tolerance so the ledger keeps both rates, but outside
    // `anchorAgreement` (3 days) so `trackingAnchor` lands on the 10th. Prefill must preserve
    // the full observed price history instead of clipping out the 0.99 € rate.
    @Test func priceChangePreservedWhenBillingDayShiftsOnUpgrade() throws {
        let sender = "Apple <no_reply@email.apple.com>"
        var evidence = Fixture.series("old", from: "2025-11-05", count: 5, sender: sender, name: "iCloud+",
                                      product: "50 GB", amount: "0.99")
        evidence += Fixture.series("new", from: "2026-04-10", count: 8, sender: sender, name: "iCloud+",
                                   product: "200 GB", amount: "2.99")
        let candidate = try #require(build(evidence).candidates.first)
        #expect(candidate.priceTimeline.count == 2)
        #expect(candidate.trackingAnchor == Fixture.day("2026-04-10"))
        let prefill = candidate.prefill
        #expect(prefill.priceTimeline.count == 2)
        #expect(prefill.priceTimeline[0].price == Decimal(string: "0.99"))
        #expect(prefill.priceTimeline[0].effectiveFrom == day("2025-11-05"))
        #expect(prefill.priceTimeline[1].price == Decimal(string: "2.99"))
        #expect(prefill.priceTimeline[1].effectiveFrom == day("2026-04-10"))
        #expect(prefill.anchorDate == day("2025-11-05"))
        #expect(prefill.website == "icloud.com")
    }

    // Real-world Apple iCloud+ mid-cycle upgrade: 0.99 € monthly on the 8th, a prorated 2.26 €
    // upgrade charge on 17 Aug, then 2.99 € monthly on the 17th (Sep/Oct/Nov). Both tiers stitch
    // into one series (skipping the single proration) so prefill keeps 0.99 € → 2.99 €.
    @Test func midCycleProratedUpgradeStitchesPriorPriceTier() throws {
        let sender = "Apple <no_reply@email.apple.com>"
        var evidence = Fixture.series("old", from: "2026-06-08", count: 3, sender: sender, name: "iCloud+",
                                      product: "50 GB", amount: "0.99")
        evidence.append(Fixture.mail("prorate", "2026-08-17", from: sender, name: "iCloud+",
                                     product: "200 GB", amount: "2.26"))
        evidence += Fixture.series("new", from: "2026-09-17", count: 3, sender: sender, name: "iCloud+",
                                   product: "200 GB", amount: "2.99")
        let candidate = try #require(build(evidence).candidates.first)
        #expect(!candidate.priceVaries)
        #expect(candidate.price == Decimal(string: "2.99"))
        #expect(candidate.priceTimeline.count == 2)
        let prefill = candidate.prefill
        #expect(prefill.priceTimeline.count == 2)
        #expect(prefill.priceTimeline[0].price == Decimal(string: "0.99"))
        #expect(prefill.priceTimeline[0].effectiveFrom == day("2026-06-08"))
        #expect(prefill.priceTimeline[1].price == Decimal(string: "2.99"))
        #expect(prefill.priceTimeline[1].effectiveFrom == day("2026-09-17"))
        #expect(prefill.anchorDate == day("2026-06-08"))
        #expect(prefill.website == "icloud.com")
        // Saving via SubscriptionDraft re-anchors future renewals on 17 Sep so Obolo schedules the next renewal on 17 Dec (not 8 Dec).
        let template = Subscription(name: "", categoryID: Category.unknown.id, price: 0, currency: "EUR", cycle: .monthly)
        let draft = SubscriptionDraft(template, isNew: true, prefill: prefill, calendar: Fixture.calendar)
        let saved = try #require(draft.subscription())
        let ledger = Ledger(document: StoreDocument(subscriptions: [saved]),
                            today: Fixture.day("2026-12-04"), calendar: Fixture.calendar)
        #expect(ledger.summary(id: saved.id)?.nextPayment == Fixture.day("2026-12-17"))
    }

    // Real-world Apple account with older pre-gap 0.99 € history (2024–Feb 2025 on the 19th)
    // plus unrelated App Store purchases in the handoff window: trailing-run tier stitching
    // still recovers the recent 0.99 € tier (Jul–Aug 2026 on the 8th) before the 2.99 € upgrade.
    @Test func midCycleUpgradeStitchesAcrossOlderPreGapSamePriceHistory() throws {
        let sender = "Apple <no_reply@email.apple.com>"
        var evidence = Fixture.series("ancient", from: "2024-11-19", count: 4, sender: sender, name: "iCloud+",
                                      product: "50 GB", amount: "0.99")
        evidence += Fixture.series("old", from: "2026-07-08", count: 2, sender: sender, name: "iCloud+",
                                   product: "50 GB", amount: "0.99")
        evidence.append(Fixture.mail("prorate", "2026-08-17", from: sender, name: "iCloud+",
                                     product: "200 GB", amount: "2.26"))
        // Unrelated App Store purchases during the handoff window must not block tier stitching.
        evidence.append(Fixture.mail("app1", "2026-08-20", from: sender, name: "Apple", amount: "4.99"))
        evidence.append(Fixture.mail("app2", "2026-08-29", from: sender, name: "Apple", amount: "1.99"))
        evidence.append(Fixture.mail("app3", "2026-09-05", from: sender, name: "Apple", amount: "9.99"))
        evidence += Fixture.series("new", from: "2026-09-17", count: 3, sender: sender, name: "iCloud+",
                                   product: "200 GB", amount: "2.99")
        let candidate = try #require(build(evidence).candidates.first)
        #expect(!candidate.priceVaries)
        #expect(candidate.price == Decimal(string: "2.99"))
        #expect(candidate.priceTimeline.count == 2)
        let prefill = candidate.prefill
        #expect(prefill.priceTimeline.count == 2)
        #expect(prefill.priceTimeline[0].price == Decimal(string: "0.99"))
        #expect(prefill.priceTimeline[0].effectiveFrom == day("2026-07-08"))
        #expect(prefill.priceTimeline[1].price == Decimal(string: "2.99"))
        #expect(prefill.priceTimeline[1].effectiveFrom == day("2026-09-17"))
        #expect(prefill.anchorDate == day("2026-07-08"))
        let template = Subscription(name: "", categoryID: Category.unknown.id, price: 0, currency: "EUR", cycle: .monthly)
        let draft = SubscriptionDraft(template, isNew: true, prefill: prefill, calendar: Fixture.calendar)
        let saved = try #require(draft.subscription())
        let ledger = Ledger(document: StoreDocument(subscriptions: [saved]),
                            today: Fixture.day("2026-12-04"), calendar: Fixture.calendar)
        #expect(ledger.summary(id: saved.id)?.nextPayment == Fixture.day("2026-12-17"))
    }

    @Test func varyingUtilityHasNoAnchor() throws {
        let candidate = try #require(build(LedgerSecondMailboxShapes.utility("")).candidates.first)
        #expect(candidate.priceVaries && candidate.prefill.anchorDate == nil)
        let first = try #require(candidate.firstCharge)
        #expect(first < Fixture.day("2025-12-05"))
    }

    // An early-paid renewal: the app's schedule from the payment misses the due-date-based next charge.
    @Test func earlyPaidRenewalHasNoAnchor() throws {
        let candidate = try #require(build(LedgerReplayShapes.renewal("")).candidates.first)
        #expect(candidate.prefill.anchorDate == nil && candidate.firstCharge == Fixture.day("2026-07-14"))
    }

    // Two unnamed series of one merchant are told apart by their subjects.
    @Test func unnamedSeriesTakeTheirSubjectAsLabel() {
        let products = Set(build(LedgerAccountShapes.unnamedSupplies("")).candidates.compactMap(\.product))
        #expect(products == ["Your first supply bill", "Your second supply bill"])
    }
}

struct LedgerAnchorTests {
    private let asOf = Fixture.day("2026-12-03")
    private func build(_ evidence: [MailEvidence]) -> LedgerResult { SubscriptionLedger.build(from: evidence, asOf: asOf) }
    private func day(_ iso: String) -> BillingDay { BillingDay(isoDate: iso)! }

    // 1. Due dates that wander by a few days: the anchor is the first payment, not a mid-history one.
    @Test func wanderingDueDatesAnchorAtTheFirstPayment() throws {
        let sender = "Linea Salda <fatture@lineasalda.example>"
        let dues = ["2025-12-06", "2026-01-08", "2026-02-09", "2026-03-06", "2026-04-08", "2026-05-14", "2026-06-06", "2026-07-09",
                    "2026-08-06", "2026-09-08", "2026-10-09", "2026-11-06"]
        let evidence = dues.enumerated().map { index, due in
            Fixture.mail("bill\(index)", Fixture.shift(due, days: -12), .upcomingCharge, from: sender, product: "Linea Salda Casa",
                         amount: "29.90", cycle: .monthly, next: due)
        }
        let candidate = try #require(build(evidence).candidates.first)
        #expect(!candidate.priceVaries && candidate.nextCharge == Fixture.day("2026-12-06"))
        #expect(candidate.firstCharge == Fixture.day("2025-12-06"))
        #expect(candidate.prefill.anchorDate == day("2025-12-06") && !candidate.prefill.usesPurchaseEmailDate)
        #expect(candidate.prefill.priceTimeline.first?.effectiveFrom == day("2025-12-06"))
    }

    // 2a. Cancelled with access: two yearly payments; the reference is the latest payment.
    @Test func cancelledYearlyAnchorsAtTheFirstPayment() throws {
        let sender = "Mappa Viva <billing@mappaviva.example>"
        let evidence = [Fixture.mail("y1", "2025-01-10", from: sender, product: "Mappa Viva Pro", amount: "49.00", cycle: .yearly),
                        Fixture.mail("y2", "2026-01-10", from: sender, product: "Mappa Viva Pro", amount: "49.00", cycle: .yearly),
                        Fixture.mail("c", "2026-11-20", .cancelled, from: sender, product: "Mappa Viva Pro")]
        let candidate = try #require(build(evidence).candidates.first)
        #expect(candidate.status == .cancelledWithAccess && candidate.nextCharge == nil)
        let prefill = candidate.prefill
        #expect(prefill.anchorDate == day("2025-01-10") && prefill.usesPurchaseEmailDate)
        #expect(prefill.status == .cancelled && prefill.endsOn == day("2027-01-10") && prefill.billingStoppedOn == day("2026-11-20"))
        #expect(prefill.priceTimeline.first?.effectiveFrom == day("2025-01-10"))
    }

    // 2b and 3. Twenty-five monthly payments, the latest five weeks ago, only the last one priced:
    // anchored at the first payment, and the single known rate starts there.
    @Test func overdueMonthlyAnchorsAtTheFirstPaymentWithTheRateFromThere() throws {
        let sender = "Ritmo Club <billing@ritmoclub.example>"
        var evidence = (0..<24).map { Fixture.mail("m\($0)", Fixture.shift("2024-10-28", months: $0), from: sender, certainty: .inferred) }
        evidence.append(Fixture.mail("m24", "2026-10-28", from: sender, amount: "14.99"))
        let candidate = try #require(build(evidence).candidates.first)
        #expect(candidate.nextCharge == nil && candidate.firstCharge == Fixture.day("2024-10-28"))
        let prefill = candidate.prefill
        #expect(prefill.anchorDate == day("2024-10-28") && !prefill.usesPurchaseEmailDate)
        #expect(prefill.priceTimeline.count == 1 && prefill.priceTimeline.first?.effectiveFrom == day("2024-10-28"))
        #expect(prefill.priceTimeline.first?.price == Decimal(string: "14.99"))
    }

    // 2c. A single yearly payment, no next charge: the anchor is that payment.
    @Test func singleYearlyPaymentWithoutNextCharge() throws {
        let sender = "Faro Dati <billing@farodati.example>"
        let candidate = try #require(build([Fixture.mail("y", "2025-11-20", from: sender, product: "Faro Dati Backup", amount: "59.00",
                                                         cycle: .yearly)]).candidates.first)
        #expect(candidate.nextCharge == nil)
        #expect(candidate.prefill.anchorDate == day("2025-11-20") && candidate.prefill.usesPurchaseEmailDate)
    }
}

enum LedgerOnePaymentShapes {
    private static func mail(_ id: String, _ date: String, _ kind: MailEvidence.Kind, from sender: String, subject: String,
                             product: String? = nil, amount: String? = nil, cycle: BillingCycle? = nil, next: String? = nil) -> MailEvidence {
        var item = Fixture.mail(id, date, kind, from: sender, product: product, amount: amount, cycle: cycle, next: next)
        item.subject = subject
        return item
    }

    /// One plan, three mails a month: a reminder nine days before, an invoice from a second
    /// address three days before (both due on the payment day), and the receipt.
    static func threeMails(_ p: String, reminderProduct: String? = nil, receiptProduct: String? = nil) -> [MailEvidence] {
        (0..<13).flatMap { month -> [MailEvidence] in
            let paid = Fixture.shift("2025-11-20", months: month)
            return [mail(p + "remind\(month)", Fixture.shift(paid, days: -9), .upcomingCharge, from: "Brillo Box <billing@brillobox.example>",
                         subject: "Your Brillo Box plan renews soon", product: reminderProduct, amount: "6.99", cycle: .monthly, next: paid),
                    mail(p + "invoice\(month)", Fixture.shift(paid, days: -3), .upcomingCharge, from: "Brillo Box <invoices@brillobox.example>",
                         subject: "Brillo Box invoice", amount: "6.99", cycle: .monthly, next: paid),
                    mail(p + "receipt\(month)", paid, .charge, from: "Brillo Box <billing@brillobox.example>",
                         subject: "Your Brillo Box receipt", product: receiptProduct, amount: "6.99", cycle: .monthly)]
        }
    }

    /// The commonest form: a reminder seven days before and the receipt, no cycle, no product.
    static func reminderAndReceipt(_ p: String) -> [MailEvidence] {
        (0..<13).flatMap { month -> [MailEvidence] in
            let paid = Fixture.shift("2025-11-20", months: month)
            return [mail(p + "remind\(month)", Fixture.shift(paid, days: -7), .upcomingCharge, from: "Chiavetta <billing@chiavetta.example>",
                         subject: "Your subscription renews in 7 days", amount: "4.50", next: paid),
                    mail(p + "receipt\(month)", paid, .charge, from: "Chiavetta <billing@chiavetta.example>",
                         subject: "Thanks for your payment", amount: "4.50")]
        }
    }
}

struct LedgerOnePaymentTests {
    private let asOf = Fixture.day("2026-12-03")
    private func build(_ evidence: [MailEvidence]) -> LedgerResult { SubscriptionLedger.build(from: evidence, asOf: asOf) }

    @Test func reminderInvoiceAndReceiptAreOneSubscription() throws {
        let result = build(LedgerOnePaymentShapes.threeMails(""))
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.price == Decimal(string: "6.99") && candidate.cycle == .monthly && candidate.evidence.count == 39)
        // A single candidate is never named after a mail subject.
        #expect(candidate.product == nil)
    }

    @Test func reminderAndReceiptAreOneSubscription() throws {
        let result = build(LedgerOnePaymentShapes.reminderAndReceipt(""))
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.price == Decimal(string: "4.50") && candidate.cycle == .monthly && candidate.product == nil)
    }

    // Product names that differ between the reminder and the receipt do not split the plan.
    @Test func planNamedDifferentlyIsOneSubscription() {
        for (reminder, receipt) in [("Plus plan", nil), ("Plus plan", "Brillo Box Plus"), ("Plus plan", "Plus")] as [(String, String?)] {
            let result = build(LedgerOnePaymentShapes.threeMails("", reminderProduct: reminder, receiptProduct: receipt))
            #expect(result.candidates.count == 1 && result.dismissed.isEmpty, "\(reminder) / \(receipt ?? "none")")
        }
    }

    // Two supplies billed on one day with different amounts stay two, each labelled by its subject.
    @Test func twoUnnamedSuppliesStayTwo() {
        let result = build(LedgerAccountShapes.unnamedSupplies(""))
        #expect(result.candidates.count == 2)
        #expect(Set(result.candidates.compactMap(\.product)) == ["Your first supply bill", "Your second supply bill"])
    }
}
