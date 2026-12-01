import Foundation
import Testing

struct PlayReceiptTests {
    private let eventDate = Date(timeIntervalSince1970: 1_798_000_000)

    private func parse(_ body: String, subject: String = "Google Play", sender: String = "Google Play <googleplay-noreply@google.com>") -> PlayReceipt? {
        PlayReceipt.parse(BillingMessage(subject: subject, sender: sender, body: body, source: ""), date: eventDate)
    }

    private func day(_ date: String) -> Date? {
        ISO8601DateFormatter().date(from: date + "T00:00:00Z")
    }

    @Test func senderIsTheExactMailbox() {
        #expect(PlayReceipt.isPlaySender("Google Play <GOOGLEPLAY-NOREPLY@GOOGLE.COM>"))
        #expect(PlayReceipt.isPlaySender("googleplay-noreply@google.com"))
        #expect(!PlayReceipt.isPlaySender("Google Play <googleplay-noreply@google.com.test>"))
        #expect(!PlayReceipt.isPlaySender("googleplay-noreply@google.com <foo@example.test>"))
        #expect(!PlayReceipt.isPlaySender("Google Play <support@google.com>"))
    }

    @Test func paidRenewalKeepsItsGrossAmountDateAndSafeMethod() throws {
        let payment = try #require(parse("""
        Your subscription from Example Developer on Google Play continues and you've been charged.
        Order number: SOP.1234-5678-9012-34567..4
        Order date: Dec 14, 2026 10:15 AM CET
        Your account: sample@example.test
        Item Price
        200 GB (Example Storage) (by Example Developer) €1.99/month
        Auto-renewing subscription
        Tax: €0.44
        Total: €2.43/month
        Payment method: Revolut (Visa •••• 1234)
        By subscribing, you authorize these payments until canceled. Learn how to cancel.
        If your subscription is cancelled you can still access your account.
        """, subject: "Your Google Play Order Receipt from Dec 14, 2026"))
        #expect(payment.kind == .payment)
        #expect(payment.plan == "200 GB (Example Storage)")
        #expect(payment.amount == Decimal(string: "2.43") && payment.currency == "EUR")
        #expect(payment.date == day("2026-12-14") && payment.renewalDate == nil)
        #expect(payment.orderID == "SOP.1234-5678-9012-34567..4" && payment.orderBase == "SOP.1234-5678-9012-34567")
        #expect(payment.cycle == .monthly)
        #expect(payment.paymentMethod == "Revolut" && !payment.excerpt.contains("1234"))
    }

    @Test func italianReminderKeepsTheRenewalSeparateFromTheNotice() throws {
        let reminder = try #require(parse("""
        Il tuo abbonamento a Example Plus su Google Play si rinnoverà a 9,99 € al mese il 28 dicembre 2026.
        """, subject: "Il tuo abbonamento a Example Plus sta per rinnovarsi"))
        #expect(reminder.kind == .renewalReminder)
        #expect(reminder.plan == "Example Plus")
        #expect(reminder.date == eventDate && reminder.renewalDate == day("2026-12-28"))
        #expect(reminder.amount == Decimal(string: "9.99") && reminder.currency == "EUR")
        #expect(reminder.cycle == .monthly)
    }

    @Test func aCancellationHasAnAbsoluteAccessEnd() throws {
        let cancelled = try #require(parse("""
        Your subscription to Example Plus has been cancelled.
        You’ll continue to have access to your subscription until January 3, 2027.
        """, subject: "Your subscription to Example Plus has been cancelled"))
        #expect(cancelled.kind == .cancelled && cancelled.amount == nil)
        #expect(cancelled.plan == "Example Plus" && cancelled.date == eventDate)
        #expect(cancelled.accessEndDate == day("2027-01-03"))
        let italian = try #require(parse("""
        Hai annullato l'abbonamento a Esempio Mensile.
        Potrai continuare a utilizzare i contenuti fino al 3 gennaio 2027.
        """))
        #expect(italian.kind == .cancelled && italian.accessEndDate == day("2027-01-03"))
    }

    @Test func orderOnlyStatusIsRetainedForExactGrouping() throws {
        let cancelled = try #require(parse("""
        Your subscription has been cancelled.
        Order number: GPA.1234-5678-9012-34567..2
        Access end date: January 3, 2027
        """))
        #expect(cancelled.plan.isEmpty && cancelled.kind == .cancelled)
        #expect(cancelled.orderBase == "GPA.1234-5678-9012-34567" && cancelled.accessEndDate == day("2027-01-03"))
        #expect(parse("Your subscription has been cancelled. Access end date: January 3, 2027") == nil)
        #expect(parse("Your subscription is suspended. Order number: GPA.1234-5678-9012-34567..bad") == nil)
        let named = try #require(parse("""
        Your Google One subscription from Google LLC on Google Play has been canceled.
        Your subscription will end on July 19, 2027.
        """))
        #expect(named.plan == "Google One" && named.accessEndDate == day("2027-07-19"))
    }

    @Test func namedReminderUsesTheLabeledPriceAndCadence() throws {
        let yearly = try #require(parse("""
        Your subscription to Example Plus will renew soon.
        Price: €19.99/year
        Next payment date: July 19, 2027
        """))
        #expect(yearly.kind == .renewalReminder && yearly.amount == Decimal(string: "19.99") && yearly.currency == "EUR")
        #expect(yearly.cycle == .yearly && yearly.renewalDate == day("2027-07-19"))
    }

    @Test func recognizesBillingProblemsAndExplicitStateChanges() throws {
        let failed = try #require(parse("Payment for Example Plus has failed."))
        #expect(failed.kind == .billingProblem && failed.plan == "Example Plus")
        let paused = try #require(parse("Your subscription to Example Plus is suspended."))
        #expect(paused.kind == .suspended)
        let active = try #require(parse("Your subscription to Example Plus has been reactivated."))
        #expect(active.kind == .reactivated)
        let ended = try #require(parse("L'abbonamento a Example Plus è scaduto."))
        #expect(ended.kind == .expired)
    }

    @Test func introductoryPriceNeedsAStatedFutureAmountAndDate() throws {
        let offer = try #require(parse("""
        Your introductory price for Example Plus is ending.
        You will be charged €39.99/year starting Jan 3, 2027.
        """))
        #expect(offer.kind == .introPriceEnding && offer.cycle == .yearly)
        #expect(offer.amount == Decimal(string: "39.99") && offer.renewalDate == day("2027-01-03"))
        #expect(parse("Your introductory price for Example Plus is ending.") == nil)
        let dateOnly = try #require(parse("Your introductory price for Example Plus ends on Jan 3, 2027."))
        #expect(dateOnly.amount == nil && dateOnly.renewalDate == nil && dateOnly.introEndDate == day("2027-01-03"))
    }

    @Test func skuRequiresOneValidatedGoogleSubscriptionURL() throws {
        let url = "https://play.google.com/store/account/subscriptions?package=com.example.plus&amp;sku=yearly"
        #expect(PlayReceipt.productSKU(in: url) == "com.example.plus:yearly")
        #expect(PlayReceipt.productSKU(in: url.replacingOccurrences(of: "play.google.com", with: "play.google.com.example.test")) == nil)
        var message = BillingMessage(subject: "Your subscription to Example Plus will renew soon.",
                                     sender: "googleplay-noreply@google.com", body: url, source: "")
        message.playSKU = "com.example.other:monthly"
        #expect(try #require(PlayReceipt.parse(message, date: eventDate)).sku == nil)
    }

    @Test func aMixedCartIsNotAttributedToTheSubscription() {
        #expect(parse("""
        Your subscription to Example Plus has renewed.
        Item Price
        Example Plus €9.99/month
        Separate purchase €2.99
        Auto-renewing subscription
        Total: €12.98
        """) == nil)
    }

    @Test func ignoresUnrelatedMessagesAndMalformedOrderSuffixes() {
        #expect(parse("Item Price Example Game €9.99 Total: €9.99 Order number: GPA.1234-5678-9012-34567",
                      subject: "Your Google Play Order Receipt from Dec 14, 2026") == nil)
        #expect(parse("Learn how your subscription is cancelled when a new one starts.",
                      subject: "Google Play terms of service update") == nil)
        #expect(parse("Cancel your subscription. Learn how to cancel.") == nil)
        #expect(parse("Your subscription to Example Plus has renewed. Order number: GPA.1234-5678-9012-34567..bad Item Price Example Plus €9.99 Total: €9.99")?.orderID == nil)
    }
}
