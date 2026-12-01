import Foundation
import Testing

struct PayPalReceiptTests {
    private let fallback = Date(timeIntervalSince1970: 1_798_000_000)

    private func parse(_ body: String, subject: String = "PayPal", sender: String = "PayPal <service@paypal.it>") -> PayPalReceipt? {
        PayPalReceipt.parse(BillingMessage(subject: subject, sender: sender, body: body, source: ""), date: fallback)
    }

    @Test func senderUsesOnlyTheAddressDomain() {
        #expect(PayPalReceipt.isPayPalSender("PayPal <SERVICE@PAYPAL.COM>"))
        #expect(PayPalReceipt.isPayPalSender("servizio@paypal.it"))
        #expect(PayPalReceipt.isPayPalSender("service@intl.paypal.com"))
        #expect(!PayPalReceipt.isPayPalSender("service@unknown.paypal.com"))
        #expect(!PayPalReceipt.isPayPalSender("PayPal service@paypal.com <mail@evil.test>"))
        #expect(!PayPalReceipt.isPayPalSender("PayPal <service@paypal.com.evil.test>"))
        #expect(!PayPalReceipt.isPayPalSender("PayPal <service@notpaypal.com>"))
        #expect(!PayPalReceipt.isPayPalSender("PayPal"))
    }

    @Test func italianTopUpUsesTheMerchantChargeAndTransactionDate() throws {
        let receipt = try #require(parse("""
        Hai inviato un pagamento di 5,00 € EUR a Very Mobile (incassi@example.test).
        ID transazione: 29S11111111111111
        Data transazione: 30 settembre 2026
        Totale carrello 12,00 €
        Pagato con carta di credito 7,00 €
        """, subject: "Hai inviato un pagamento a Very Mobile"))
        #expect(receipt.kind == .payment)
        #expect(receipt.merchant == "Very Mobile")
        #expect(receipt.merchantIdentifier == "incassi@example.test")
        #expect(receipt.amount == 5 && receipt.currency == "EUR")
        #expect(receipt.transactionID == "29S11111111111111")
        let day = ISO8601DateFormatter().date(from: "2026-09-30T00:00:00Z")
        #expect(receipt.date == day)
        #expect(receipt.cycle == nil)
    }

    @Test func flattenedHTMLAndACompleteShortSnippet() throws {
        let receipt = try #require(parse("""
        <h1>You sent a payment of</h1><p>$1,234.50&nbsp;USD</p><p>to Example Media Ltd.</p>
        <p>Transaction ID: 39S11111111111111</p><p>View transaction https://example.test/private</p>
        """, sender: "service@paypal.com"))
        #expect(receipt.merchant == "Example Media Ltd")
        #expect(receipt.amount == Decimal(string: "1234.50") && receipt.currency == "USD")
        #expect(!receipt.excerpt.contains("private"))
        let snippet = try #require(parse("Vous avez envoyé un paiement de 4,25 € EUR à Exemple Mobile.",
                                         sender: "service@paypal.fr"))
        #expect(snippet.merchant == "Exemple Mobile" && snippet.amount == Decimal(string: "4.25"))
        #expect(snippet.date == fallback)
    }

    @Test func automaticPaymentEventsDoNotCountAsCharges() throws {
        let authorized = try #require(parse("""
        You set up automatic payments with Example Media
        Billing agreement ID: B-12ABCDEF
        """, sender: "service@paypal.com"))
        #expect(authorized.kind == .authorization && authorized.amount == nil)
        #expect(authorized.agreementID == "B-12ABCDEF")
        let cancelled = try #require(parse("Your automatic payment to Example Media has been canceled.",
                                           sender: "service@paypal.com"))
        #expect(cancelled.kind == .cancelled && cancelled.amount == nil)
        #expect(cancelled.merchant == "Example Media")
    }

    @Test func outgoingAutomaticPaymentIsDistinctFromItsAuthorization() throws {
        let payment = try #require(parse("You've sent an automatic payment of £7.99 GBP to Example Media.",
                                          sender: "service@paypal.co.uk"))
        #expect(payment.kind == .payment && payment.amount == Decimal(string: "7.99"))
        let authorization = try #require(parse("You authorized a payment of $17.69 USD to OVH.",
                                                sender: "service@paypal.com"))
        #expect(authorization.kind == .authorization && authorization.amount == Decimal(string: "17.69"))
        #expect(authorization.currency == "USD" && authorization.merchant == "OVH")
        let italian = try #require(parse("Hai autorizzato un pagamento di $17,69 USD a OVH."))
        #expect(italian.kind == .authorization && italian.amount == authorization.amount && italian.currency == "USD")
    }

    @Test func excludesNonOutgoingAndNonSettledTemplates() {
        #expect(parse("Hai ricevuto un pagamento di 10,00 € EUR da Example Mobile.") == nil)
        #expect(parse("Hai inviato un pagamento di 10,00 € a Example Mobile. Stato: In sospeso.") == nil)
        #expect(parse("You sent €10.00 to Example Mobile.", subject: "Your monthly PayPal statement") == nil)
        #expect(parse("You sent €10.00 to Example Mobile.", subject: "Your refund is ready") == nil)
        #expect(parse("You sent €10.00 to Example Mobile.", sender: "PayPal <sender@example.test>") == nil)
        #expect(parse("Shopping cart total €10.00; payment method funding €20.00") == nil)
    }

    @Test func readsStructuredReceiptSectionsWithoutTreatingConflictsAsSpend() throws {
        let base = BillingMessage(subject: "PayPal receipt", sender: "service@paypal.com", body: "View details", source: "")
        var message = base
        message.receiptSections = ["You sent €12.00 to Example Mobile."]
        let payment = try #require(PayPalReceipt.parse(message, date: fallback))
        #expect(payment.kind == .payment && payment.amount == 12 && payment.currency == "EUR")
        message.receiptSections?.append("You sent €14.00 to Example Mobile.")
        let conflict = try #require(PayPalReceipt.parse(message, date: fallback))
        #expect(conflict.kind == .payment && conflict.amount == nil && conflict.currency == nil)
    }

    @Test func conflictingAmountsAreNotExposedAsPaymentAmounts() throws {
        let receipt = try #require(parse("You sent $12.00 USD to Example Media. Transaction amount: $20.00 USD",
                                         sender: "service@paypal.com"))
        #expect(receipt.kind == .payment)
        #expect(receipt.amount == nil && receipt.currency == nil)
    }
}
