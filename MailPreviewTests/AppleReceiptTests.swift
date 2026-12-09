import Foundation
import OboloCore
import Testing
@testable import OboloImport

struct AppleReceiptTests {
    private let sampleDate = ISO8601DateFormatter().date(from: "2026-12-03T10:00:00Z")!

    /// Noon UTC on a yyyy-MM-dd day.
    private static func noon(_ day: String) -> Date {
        ISO8601DateFormatter().date(from: day + "T12:00:00Z")!
    }

    /// Midnight UTC on a yyyy-MM-dd day: how the parser stores calendar dates.
    private static func day(_ day: String) -> Date {
        ISO8601DateFormatter().date(from: day + "T00:00:00Z")!
    }

    private static func message(_ fixture: AppleFixture, body: String? = nil, subject: String? = nil) -> BillingMessage {
        BillingMessage(subject: subject ?? fixture.subject, sender: fixture.sender, body: body ?? fixture.body, source: "")
    }

    private static func parse(_ fixture: AppleFixture, body: String? = nil, subject: String? = nil, date: String? = nil) -> [AppleReceipt]? {
        AppleReceipt.parse(message(fixture, body: body, subject: subject), date: noon(date ?? fixture.date))
    }

    private static func lines(_ lines: [String]) -> String { lines.joined(separator: "\n") }

    // MARK: - Expected results

    struct Expected: Sendable, CustomTestStringConvertible {
        let fixture: AppleFixture
        let kind: AppleReceipt.Kind
        let merchant: String
        let product: String?
        let amount: String?
        let cycle: BillingCycle?
        let renews: String?
        var ends: String? = nil
        var order: String? = nil
        var testDescription: String { fixture.name }
    }

    static let single: [Expected] = [
        Expected(fixture: AppleFixtures.oldEnAppWeekly, kind: .payment, merchant: "Glowpath", product: "Glowpath Premium",
                 amount: "19.99", cycle: .weekly, renews: "2023-04-17", order: "MXXL4AB1CD"),
        Expected(fixture: AppleFixtures.oldItAppMonthly, kind: .payment, merchant: "Tidewell", product: "Tidewell Pro",
                 amount: "11.99", cycle: .monthly, renews: "2024-03-26", order: "MXXL4AB1CD"),
        Expected(fixture: AppleFixtures.oldItAppYearlyTwoBrackets, kind: .payment, merchant: "Ironlog Workout Tracker Gym Log",
                 product: "Ironlog PRO", amount: "33.99", cycle: .yearly, renews: "2026-01-30"),
        Expected(fixture: AppleFixtures.oldEnAppMonthlyNoDevice, kind: .payment, merchant: "Quill Bot", product: nil,
                 amount: "18.00", cycle: .monthly, renews: "2026-11-24"),
        Expected(fixture: AppleFixtures.oldEnIcloud, kind: .payment, merchant: "iCloud+", product: "50 GB",
                 amount: "0.99", cycle: .monthly, renews: "2025-02-08"),
        Expected(fixture: AppleFixtures.oldItIcloud, kind: .payment, merchant: "iCloud+", product: "50 GB",
                 amount: "0.99", cycle: .monthly, renews: "2025-03-08"),
        Expected(fixture: AppleFixtures.newEnIcloud, kind: .payment, merchant: "iCloud+", product: "200 GB",
                 amount: "2.99", cycle: .monthly, renews: "2026-12-17", order: "MXXSK1AB2C"),
        Expected(fixture: AppleFixtures.newItIcloud, kind: .payment, merchant: "iCloud+", product: "50 GB",
                 amount: "0.99", cycle: .monthly, renews: "2025-04-08"),
        Expected(fixture: AppleFixtures.newItIcloudWithDeviceLine, kind: .payment, merchant: "iCloud+", product: "50 GB",
                 amount: "0.99", cycle: .monthly, renews: "2026-07-08"),
        Expected(fixture: AppleFixtures.newEnAppMonthly, kind: .payment, merchant: "Lumen Coach", product: "Pro Monthly",
                 amount: "34.99", cycle: .monthly, renews: "2026-09-05", order: "MXXSK1AB2C"),
        Expected(fixture: AppleFixtures.newItAppYearly, kind: .payment, merchant: "Calorix", product: "Calorix PRO",
                 amount: "8.90", cycle: .yearly, renews: "2027-01-17"),
        Expected(fixture: AppleFixtures.noticeEnRenewal, kind: .renewalReminder, merchant: "Quill Bot", product: nil,
                 amount: "35.00", cycle: .monthly, renews: "2026-11-24"),
        Expected(fixture: AppleFixtures.noticeItRenewal, kind: .renewalReminder, merchant: "Ironlog Workout Tracker Gym Log",
                 product: "Ironlog PRO", amount: "33.99", cycle: .yearly, renews: "2026-01-30"),
        Expected(fixture: AppleFixtures.noticeEnExpiring, kind: .cancelled, merchant: "Lumen Coach", product: "Pro Monthly",
                 amount: nil, cycle: .monthly, renews: nil, ends: "2026-09-05"),
        Expected(fixture: AppleFixtures.noticeItExpiring, kind: .cancelled, merchant: "Storytide", product: "FR - Storytide iOS Monthly",
                 amount: nil, cycle: .monthly, renews: nil, ends: "2024-06-27"),
        Expected(fixture: AppleFixtures.noticeEnConfirmedWithOffer, kind: .started, merchant: "Quill Bot", product: nil,
                 amount: "35.00", cycle: .monthly, renews: "2026-11-24"),
        Expected(fixture: AppleFixtures.noticeItConfirmation, kind: .started, merchant: "Ironlog Workout Tracker Gym Log",
                 product: "Ironlog PRO", amount: "33.99", cycle: .yearly, renews: "2026-01-30"),
        Expected(fixture: AppleFixtures.noticeEnIcloudConfirmation, kind: .started, merchant: "iCloud+", product: "50 GB",
                 amount: "0.99", cycle: .monthly, renews: "2023-07-19"),
        Expected(fixture: AppleFixtures.noticeEnIcloudChargeReminder, kind: .renewalReminder, merchant: "iCloud+", product: "200 GB",
                 amount: "2.99", cycle: .monthly, renews: "2026-12-17"),
        Expected(fixture: AppleFixtures.noticeItIcloudChargeReminder, kind: .renewalReminder, merchant: "iCloud+", product: "50 GB",
                 amount: "0.99", cycle: .monthly, renews: "2026-07-08"),
        // Round 2: shapes declined by the first version.
        Expected(fixture: AppleFixtures.oldEnIcloudLettersOnlyOrder, kind: .payment, merchant: "iCloud+", product: "50 GB",
                 amount: "0.99", cycle: .monthly, renews: "2025-02-08", order: "MXXLZFVDNY"),
        Expected(fixture: AppleFixtures.newEnIcloudLettersOnlyOrder, kind: .payment, merchant: "iCloud+", product: "200 GB",
                 amount: "2.99", cycle: .monthly, renews: "2026-12-17", order: "MXXLZFVDNY"),
        Expected(fixture: AppleFixtures.noticeItRenewalWeekly, kind: .renewalReminder, merchant: "Glowpath", product: "Glowpath Boost",
                 amount: "7.99", cycle: .weekly, renews: "2024-04-27"),
        Expected(fixture: AppleFixtures.noticeItConfirmationWeekly, kind: .started, merchant: "Glowpath", product: "Glowpath Boost",
                 amount: "7.99", cycle: .weekly, renews: "2024-04-27"),
        Expected(fixture: AppleFixtures.noticeEnConfirmation2023, kind: .started, merchant: "Glowpath", product: "Glowpath Premium",
                 amount: "19.99", cycle: .weekly, renews: "2023-04-17"),
        Expected(fixture: AppleFixtures.noticeItConfirmationFreeTrial, kind: .started, merchant: "Tidewell", product: "Tidewell Pro",
                 amount: "11.99", cycle: .monthly, renews: "2024-02-26"),
    ]

    private static func check(_ receipt: AppleReceipt, _ expected: Expected) {
        let name = expected.fixture.name
        #expect(receipt.kind == expected.kind, "\(name)")
        #expect(receipt.merchant == expected.merchant, "\(name)")
        #expect(receipt.plan == expected.product, "\(name)")
        #expect(receipt.amount == expected.amount.flatMap { Decimal(string: $0) }, "\(name)")
        #expect(receipt.currency == (expected.amount == nil ? nil : "EUR"), "\(name)")
        #expect(receipt.cycle == expected.cycle, "\(name)")
        #expect(receipt.renewalDate == expected.renews.map(day), "\(name)")
        #expect(receipt.accessEndDate == expected.ends.map(day), "\(name)")
        if let order = expected.order { #expect(receipt.orderID == order, "\(name)") }
    }

    @Test(arguments: single)
    func readsEachObservedLayout(_ expected: Expected) throws {
        let receipts = try #require(Self.parse(expected.fixture), "\(expected.fixture.name) not recognised")
        try #require(receipts.count == 1, "\(expected.fixture.name): \(receipts.count) items")
        Self.check(receipts[0], expected)
    }

    @Test func readsMultiItemInvoicesAndSkipsOneOffs() throws {
        let two = try #require(Self.parse(AppleFixtures.constructedNewEnTwoSubscriptions))
        try #require(two.count == 2)
        Self.check(two[0], Expected(fixture: AppleFixtures.constructedNewEnTwoSubscriptions, kind: .payment, merchant: "Lumen Coach",
                                    product: "Pro Monthly", amount: "34.99", cycle: .monthly, renews: "2026-09-05", order: "MXXSK1AB2C"))
        Self.check(two[1], Expected(fixture: AppleFixtures.constructedNewEnTwoSubscriptions, kind: .payment, merchant: "Tidewell Notes",
                                    product: "Tidewell Plus", amount: "39.99", cycle: .yearly, renews: "2027-08-04", order: "MXXSK1AB2C"))

        let mixed = try #require(Self.parse(AppleFixtures.constructedNewEnSubscriptionAndOneOff))
        try #require(mixed.count == 1)
        Self.check(mixed[0], Expected(fixture: AppleFixtures.constructedNewEnSubscriptionAndOneOff, kind: .payment, merchant: "Lumen Coach",
                                      product: "Pro Monthly", amount: "34.99", cycle: .monthly, renews: "2026-09-05"))

        let old = try #require(Self.parse(AppleFixtures.constructedOldEnTwoSubscriptionsAndOneOff))
        try #require(old.count == 2)
        Self.check(old[0], Expected(fixture: AppleFixtures.constructedOldEnTwoSubscriptionsAndOneOff, kind: .payment, merchant: "Glowpath",
                                    product: "Glowpath Premium", amount: "9.99", cycle: .monthly, renews: "2023-05-10", order: "MXXL4AB1CD"))
        Self.check(old[1], Expected(fixture: AppleFixtures.constructedOldEnTwoSubscriptionsAndOneOff, kind: .payment, merchant: "iCloud+",
                                    product: "50 GB", amount: "0.99", cycle: .monthly, renews: "2023-05-10", order: "MXXL4AB1CD"))
    }

    @Test func invoicesReadTheSameWithoutInlineImages() throws {
        let invoices = AppleFixtures.all.filter { $0.name.hasPrefix("old-") || $0.name.hasPrefix("new-") || $0.name.hasPrefix("constructed-") }
        #expect(invoices.count == 19)
        for fixture in invoices {
            let withImages = Self.parse(fixture)
            let withoutImages = Self.parse(fixture, body: fixture.body.replacingOccurrences(of: "\u{FFFC}", with: ""))
            #expect(withImages != nil, "\(fixture.name)")
            #expect(withImages == withoutImages, "\(fixture.name)")
        }
    }

    @Test func oneOffInvoicesAreRecognisedWithNothingToRecordAndNoModelCall() async throws {
        for fixture in [AppleFixtures.oldEnMovieRental, AppleFixtures.oldEnInAppPurchase, AppleFixtures.oldEnInAppPurchaseNoItemName] {
            #expect(Self.parse(fixture) == [], "\(fixture.name)")
            MailExtraction.resetStats()
            let evidence = try await MailExtraction.evidence(in: Self.message(fixture), date: Self.noon(fixture.date), messageID: fixture.name)
            #expect(evidence.isEmpty, "\(fixture.name)")
            #expect(MailExtraction.stats.modelCalls == 0, "\(fixture.name)")
            #expect(MailExtraction.stats.routes[.parser] == 1, "\(fixture.name)")
        }
    }

    @Test func invoiceAndNoticeOfOneAppShareTheMerchantIdentity() throws {
        let pairs = [
            (AppleFixtures.oldItAppYearlyTwoBrackets, AppleFixtures.noticeItRenewal),
            (AppleFixtures.newEnAppMonthly, AppleFixtures.noticeEnExpiring),
            (AppleFixtures.oldEnIcloud, AppleFixtures.noticeEnIcloudChargeReminder),
            (AppleFixtures.newItIcloud, AppleFixtures.noticeEnIcloudConfirmation),
        ]
        for (invoice, notice) in pairs {
            let left = try #require(Self.parse(invoice)?.first)
            let right = try #require(Self.parse(notice)?.first)
            let leftEvidence = MailExtraction.evidence(from: left, message: Self.message(invoice), messageID: invoice.name)
            let rightEvidence = MailExtraction.evidence(from: right, message: Self.message(notice), messageID: notice.name)
            #expect(leftEvidence.merchant.key == rightEvidence.merchant.key, "\(invoice.name) vs \(notice.name)")
            #expect(leftEvidence.channel == .appStore && leftEvidence.kind == .charge)
        }
    }

    @Test func ambiguousNumericRenewalDateFollowsTheStatedCycle() throws {
        let fixture = AppleFixtures.oldItAppMonthly
        // Mail of 3 December 2026: "03/01/2027" is 3 January (one month on), not 1 March.
        let body = fixture.body.replacingOccurrences(of: "Si rinnova il 26/03/2024", with: "Si rinnova il 03/01/2027")
        let receipts = try #require(Self.parse(fixture, body: body, date: "2026-12-03"))
        #expect(receipts.count == 1 && receipts[0].renewalDate == Self.day("2027-01-03"))

        // Without a stated period the two readings cannot be told apart.
        let unstated = body.replacingOccurrences(of: "Tidewell Pro (Mensile)", with: "Tidewell Pro")
        #expect(Self.parse(fixture, body: unstated, date: "2026-12-03") == nil)
    }

    @Test func periodAbbreviationsAfterTheSlashAndATrailingFullStop() {
        let expected: [(String, BillingCycle)] = [
            ("week", .weekly), ("wk", .weekly), ("sett.", .weekly), ("sett", .weekly), ("1 sett.", .weekly), ("settimana", .weekly),
            ("month", .monthly), ("mo.", .monthly), ("mese", .monthly), ("1 mese", .monthly), ("Monthly.", .monthly),
            ("year", .yearly), ("yr.", .yearly), ("anno", .yearly), ("1 anno", .yearly), ("Annuale", .yearly),
        ]
        for (text, cycle) in expected { #expect(AppleReceipt.period(text) == cycle, "\(text)") }
        #expect(AppleReceipt.period("settore") == nil && AppleReceipt.period("Premium.") == nil)
    }

    @Test func titlesDifferingInCaseAndTaglineShareTheMerchantIdentity() {
        let sender = "Apple <no_reply@email.apple.com>"
        let upper = MerchantResolver.identity(named: AppleReceipt.merchantName("CALORIX: Conta Calorie"), sender: sender)
        let lower = MerchantResolver.identity(named: AppleReceipt.merchantName("Calorix - Conta calorie e dieta"), sender: sender)
        #expect(upper.key == lower.key && upper.key == "calorix")
    }

    @Test func theFreeTrialConfirmationTakesTheDateOnThePriceLine() throws {
        let fixture = AppleFixtures.noticeItConfirmationFreeTrial
        // Another future date in the letter that differs from the price line's: not recognised.
        let body = fixture.body.replacingOccurrences(of: "Il tuo abbonamento si rinnova automaticamente a meno che non venga annullato.",
                                                     with: "Il tuo abbonamento si rinnova automaticamente il giorno 27/02/2024.")
        #expect(body != fixture.body)
        #expect(Self.parse(fixture, body: body) == nil)
    }

    // MARK: - Not recognised

    @Test func aLabelWhoseValueIsMissingIsNotTakenForAnOrderNumberNorTheOtherWayRound() {
        let fixture = AppleFixtures.oldEnIcloudLettersOnlyOrder
        // `ORDER ID` followed by `DOCUMENT NO.`.
        let noValue = fixture.body.replacingOccurrences(of: "ORDER ID\nMXXLZFVDNY\n", with: "ORDER ID\n")
        #expect(noValue != fixture.body && Self.parse(fixture, body: noValue) == nil)
        // `ORDER ID` followed by `SEQUENCE NO.` and its value: the label is not a value.
        let shuffled = fixture.body.replacingOccurrences(of: "SEQUENCE NO.\n1-7300000001\nORDER ID\nMXXLZFVDNY\n",
                                                         with: "ORDER ID\nSEQUENCE NO.\n1-7300000001\n")
        #expect(shuffled != fixture.body && Self.parse(fixture, body: shuffled) == nil)
        // `ORDER ID` followed by another two-word label.
        let labelled = fixture.body.replacingOccurrences(of: "ORDER ID\nMXXLZFVDNY\n", with: "ORDER ID\nINVOICE DATE\n08 Jan 2025\n")
        #expect(labelled != fixture.body && Self.parse(fixture, body: labelled) == nil)
        // The ten-capital value is a value: the order number is read, and `SEQUENCE NO.` keeps its value.
        #expect(Self.parse(fixture)?.first?.orderID == "MXXLZFVDNY")
        // A ten-capital order number in the newer layout, and a label-shaped value there is not one.
        #expect(Self.parse(AppleFixtures.newEnIcloudLettersOnlyOrder)?.first?.orderID == "MXXLZFVDNY")
        let spaced = AppleFixtures.newEnIcloudLettersOnlyOrder.body.replacingOccurrences(of: "Order ID:MXXLZFVDNY", with: "Order ID:SEQUENCENO.")
        #expect(Self.parse(AppleFixtures.newEnIcloudLettersOnlyOrder, body: spaced)?.first?.orderID == nil)
    }

    @Test func priceOnTheTitleLineIsNotRecognised() {
        let body = Self.lines([
            "\u{FFFC} ", "Invoice", "ORDER ID", "MXXL4AB1CD", "DOCUMENT NO.", "130000000001", "", "App Store", "",
            "\u{FFFC} ", "Glowpath: Sleep, Calm & Focus 19,99\u{00A0}€", "Glowpath Premium (7 Day)", "Renews 17 Apr 2023",
            "Inclusive of VAT at 22%", "", "3,60\u{00A0}€", "", "Subtotal", "", "16,39\u{00A0}€ ", "", "VAT charged at 22%", "",
            "3,60\u{00A0}€", "", "TOTAL", "", "19,99\u{00A0}€ ",
        ])
        #expect(Self.parse(AppleFixtures.oldEnAppWeekly, body: body) == nil)
        #expect(Self.parse(AppleFixtures.oldEnAppWeekly, body: body.replacingOccurrences(of: "\u{FFFC}", with: "")) == nil)
    }

    @Test func orderLabelFollowedByAnotherLabelIsNotRecognised() {
        let fixture = AppleFixtures.oldEnAppWeekly
        let body = fixture.body.replacingOccurrences(of: "ORDER ID\nMXXL4AB1CD\n", with: "ORDER ID\n")
        #expect(body != fixture.body)
        #expect(Self.parse(fixture, body: body) == nil)
    }

    @Test func priceIncreaseNoticeIsNotRecognised() {
        let increase = Self.lines([
            "\u{FFFC} ", "Subscription renewal", "\u{FFFC} ", "Quill Bot", "Premium", "Monthly (1\u{00A0}month) ", "12,99\u{00A0}€/month ",
            "Dear Mara,", "The price of your subscription is increasing from €10.99 to €12.99 per month starting 24 December 2026.",
        ])
        #expect(Self.parse(AppleFixtures.noticeEnRenewal, body: increase, subject: "A price increase for your subscription") == nil)

        let titled = increase.replacingOccurrences(of: "Subscription renewal", with: "Price Increase")
        #expect(Self.parse(AppleFixtures.noticeEnRenewal, body: titled, subject: "A price increase for your subscription") == nil)
    }

    @Test func noticeWithoutHeaderBlockIsNotRecognised() {
        let bare = Self.lines([
            "\u{FFFC} ", "Subscription Expiring", "\u{FFFC} ", "Dear Mara,", "The following subscription will expire soon:",
            "Your Lumen Coach subscription expires on 5 September.", "To renew or learn more, review your subscription.",
        ])
        #expect(Self.parse(AppleFixtures.noticeEnExpiring, body: bare) == nil)

        let plain = Self.lines([
            "Your subscription has been cancelled.", "Subscription: Strava", "Expires on: December 20, 2026",
        ])
        #expect(Self.parse(AppleFixtures.noticeEnExpiring, body: plain, subject: "Your subscription has been cancelled") == nil)
    }

    @Test func noticeOfUnobservedWordingIsNotRecognised() {
        let fixture = AppleFixtures.noticeEnRenewal
        let french = fixture.body
            .replacingOccurrences(of: "Subscription renewal", with: "Renouvellement de l’abonnement")
            .replacingOccurrences(of: "Starting from 24 November 2026", with: "À partir du 24 novembre 2026")
        #expect(Self.parse(fixture, body: french, subject: "Renouvellement de votre abonnement") == nil)
    }

    @Test func invoiceWithUnknownTotalsWordingAndNoImagesIsNotRecognised() {
        let fixture = AppleFixtures.newEnAppMonthly
        let body = fixture.body.replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "Billing and Payment", with: "Zahlungsangaben")
            .replacingOccurrences(of: "Subtotal", with: "Teilbetrag")
        #expect(Self.parse(fixture, body: body) == nil)
    }

    @Test func invoiceWhoseTotalDisagreesIsNotRecognised() {
        let fixture = AppleFixtures.oldEnAppWeekly
        let body = fixture.body.replacingOccurrences(of: "TOTAL\n\n19,99\u{00A0}€ ", with: "TOTAL\n\n29,99\u{00A0}€ ")
        #expect(body != fixture.body)
        #expect(Self.parse(fixture, body: body) == nil)
    }

    @Test func subscriptionItemWithRenewalWordingButNoReadableDateIsNotRecognised() {
        let fixture = AppleFixtures.oldEnAppWeekly
        let body = fixture.body.replacingOccurrences(of: "Renews 17 Apr 2023", with: "Renews next week")
        #expect(Self.parse(fixture, body: body) == nil)
    }

    // MARK: - Kept from before

    @Test func securityMailFromAppleProducesNoEvidenceAndNoModelCall() async throws {
        MailExtraction.resetStats()
        let security = BillingMessage(subject: "Your Apple ID was used to sign in on a new Mac",
                                      sender: "Apple <no_reply@email.apple.com>",
                                      body: "If this was you, you can disregard this email.", source: "")
        #expect(AppleReceipt.parse(security, date: sampleDate) == nil)
        let evidence = try await MailExtraction.evidence(in: security, date: sampleDate, messageID: "sec1")
        #expect(evidence.isEmpty && MailExtraction.stats.modelCalls == 0)
    }

    @Test func appleMailBillingSubjectCoversSevenLanguagesAndDiveEntriesKeepAllHeaders() {
        let billingSubjects = [
            "Your receipt from Example",
            "La tua bolletta luce e gas è pronta",
            "Polizza auto in scadenza",
            "Confirmation de votre résiliation",
            "Ihre Kündigung wurde bestätigt",
            "Tu factura mensual está disponible",
            "Je factuur voor maart staat klaar",
            "Sua fatura mensal chegou",
            "Bienvenue chez Basic-Fit",
        ]
        for subject in billingSubjects {
            #expect(MailHeader.isBillingSubject(subject), "\(subject)")
        }
        #expect(!MailHeader.isBillingSubject("Lunch tomorrow at noon?"))

        let box = ScanMailbox(path: ["INBOX"], handle: 1)
        let rows = [
            MailHeader(id: "1", subject: "Lunch tomorrow?", identity: "<a@test>", age: 60, sender: "friend@example.test"),
            MailHeader(id: "2", subject: "Your invoice #42", identity: "<b@test>", age: 120, sender: "billing@acme.test"),
        ]
        #expect(AppleMailListing.entries(rows, mailbox: box, fetched: sampleDate).map(\.localID) == ["2"])
        #expect(AppleMailListing.diveEntries(rows, mailbox: box, fetched: sampleDate).map(\.localID) == ["1", "2"])
    }

    @Test func priceOnlyRejectsTaxAndPlanWordsAndIgnores24x7Idiom() {
        #expect(AppleReceipt.priceOnly("34,99 €") != nil)
        #expect(AppleReceipt.priceOnly("USD 4.99") != nil)
        #expect(AppleReceipt.priceOnly("VAT 3,60 €") == nil)
        #expect(AppleReceipt.priceOnly("IVA 1,60 €") == nil)
        #expect(AppleReceipt.priceOnly("PRO 9,99 €") == nil)
        #expect(AppleReceipt.priceOnly("TAX 2.00 $") == nil)

        // "24/7" without a year must not be parsed as a renewal date.
        #expect(AppleReceipt.dates(in: "24/7 Fitness Club", day: sampleDate).isEmpty)
        #expect(!AppleReceipt.dates(in: "Renews 24/07/2026", day: sampleDate).isEmpty)
    }

    @Test func ledgerHandlesNilCurrencySiblingBillsAndSameDayRetryAfterPaymentFailure() {
        let merchant = MerchantResolver.identity(named: "NordicApp", sender: "billing@nordicapp.example")
        let iso = ISO8601DateFormatter()
        // Contract with recurring monthly payments + two irregular nil-currency sibling bills (previously crashed on force-unwrap).
        let base = [
            MailEvidence(messageID: "m1", date: iso.date(from: "2026-08-01T10:00:00Z")!, channel: .direct, merchant: merchant, product: "Plus", kind: .charge, amount: Decimal(string: "9.99"), currency: "EUR", statedCycle: .monthly, subject: "Receipt"),
            MailEvidence(messageID: "m2", date: iso.date(from: "2026-09-01T10:00:00Z")!, channel: .direct, merchant: merchant, product: "Plus", kind: .charge, amount: Decimal(string: "9.99"), currency: "EUR", statedCycle: .monthly, subject: "Receipt"),
            MailEvidence(messageID: "m3", date: iso.date(from: "2026-10-01T10:00:00Z")!, channel: .direct, merchant: merchant, product: "Plus", kind: .charge, amount: Decimal(string: "9.99"), currency: "EUR", statedCycle: .monthly, subject: "Receipt"),
            // Same-day payment failure at 08:00 followed by successful retry at 14:00 should NOT stay stuck in .paymentProblem.
            MailEvidence(messageID: "f1", date: iso.date(from: "2026-11-01T08:00:00Z")!, channel: .direct, merchant: merchant, product: "Plus", kind: .paymentFailed, subject: "Payment failed"),
            MailEvidence(messageID: "m4", date: iso.date(from: "2026-11-01T14:00:00Z")!, channel: .direct, merchant: merchant, product: "Plus", kind: .charge, amount: Decimal(string: "9.99"), currency: "EUR", statedCycle: .monthly, subject: "Receipt"),
            // Irregular nil-currency sibling bills on the same merchant.
            MailEvidence(messageID: "s1", date: iso.date(from: "2026-09-12T10:00:00Z")!, channel: .direct, merchant: merchant, product: "Credits", kind: .charge, amount: Decimal(string: "50"), currency: nil, subject: "Credits"),
            MailEvidence(messageID: "s2", date: iso.date(from: "2026-10-18T10:00:00Z")!, channel: .direct, merchant: merchant, product: "Credits", kind: .charge, amount: Decimal(string: "120"), currency: nil, subject: "Credits"),
        ]
        let result = SubscriptionLedger.build(from: base, asOf: iso.date(from: "2026-11-10T12:00:00Z")!)
        let candidate = result.candidates.first
        #expect(candidate != nil && candidate?.status == .active)
    }
}
