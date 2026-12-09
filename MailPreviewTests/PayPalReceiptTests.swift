import Foundation
import Testing
@testable import OboloImport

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

    @Test func theMerchantEndsBeforeTheAddressAndTheDatePhrase() throws {
        let clean = try #require(parse("Hai inviato un pagamento di 18,40 € EUR a Rideco Mobilità.\nID transazione: 1AB23456CD7890123"))
        let key = MerchantResolver.identity(named: clean.merchant, sender: "service@paypal.it").key
        let templates = [
            "Hai inviato un pagamento di 18,40 € EUR a Rideco Mobilità (support@rideco.example) il giorno 2 dicembre 2026 10:49:18 CET",
            "Hai inviato un pagamento di 18,40 € EUR a Rideco Mobilità il giorno 7 luglio 2026 01:40:43 CEST",
            "Hai inviato un pagamento a Rideco Mobilità il giorno 7 novembre 2026 19:05:44 CET.",
            "You sent a payment of €18.40 EUR to Rideco Mobilità (support@rideco.example) on December 2, 2026 10:49:18 CET",
            "You sent a payment of €18.40 EUR to Rideco Mobilità on 2 Dec 2026 at 10:49",
            "Vous avez envoyé un paiement de 18,40 € EUR à Rideco Mobilità le 2 déc. 2026 10:49:18 CET",
            "Hai inviato un pagamento di 18,40 € EUR a Rideco Mobilità, 02/12/2026 10:49",
            "Hai inviato un pagamento di 18,40 € EUR a Rideco Mobilità <support@rideco.example>; il giorno 2026-12-02",
        ]
        for line in templates {
            let receipt = try #require(parse(line), "\(line)")
            #expect(receipt.merchant == "Rideco Mobilità", "\(line)")
            #expect(MerchantResolver.identity(named: receipt.merchant, sender: "service@paypal.it").key == key)
        }
        #expect(try #require(parse(templates[0])).merchantIdentifier == "support@rideco.example")
        // Names that merely contain a date word stay whole.
        for name in ["Caffè on Fifth", "Le Marais Studio", "Bottega 24 Ore"] {
            #expect(parse("You sent a payment of €4.00 EUR to \(name) on 3 March 2026", sender: "service@paypal.com")?.merchant == name)
        }
    }

    @Test func parsesGermanAndSpanishPayPalReceipts() throws {
        let de = try #require(parse(
            "Sie haben eine Zahlung über 14,99 € EUR an Klangwelt GmbH am 2. Dezember 2026 gesendet.\nTransaktionscode: 9DE12345XY6789012",
            subject: "Beleg für Ihre Zahlung an Klangwelt GmbH",
            sender: "PayPal <service@paypal.de>"
        ))
        #expect(de.kind == .payment && de.amount == Decimal(string: "14.99") && de.currency == "EUR")
        #expect(de.merchant == "Klangwelt GmbH" && de.transactionID == "9DE12345XY6789012")

        let es = try #require(parse(
            "Has enviado un pago de 9,99 € EUR a Nube Studio el 2 de diciembre de 2026.\nId. de transacción: 4ES98765AB4321098",
            subject: "Recibo de tu pago a Nube Studio",
            sender: "PayPal <service@paypal.es>"
        ))
        #expect(es.kind == .payment && es.amount == Decimal(string: "9.99") && es.currency == "EUR")
        #expect(es.merchant == "Nube Studio" && es.transactionID == "4ES98765AB4321098")

        let deCancel = try #require(parse(
            "Sie haben die Zahlung im Einzugsverfahren mit Klangwelt GmbH gekündigt.",
            subject: "Kündigung einer Zahlung im Einzugsverfahren",
            sender: "PayPal <service@paypal.de>"
        ))
        #expect(deCancel.kind == .cancelled && deCancel.merchant == "Klangwelt GmbH")
    }
}
