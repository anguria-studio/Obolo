import Foundation
import OboloCore
import Testing
@testable import OboloImport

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

    private static let eeaReceipt = """
    Google Play
    Thank you
    Your subscription from Google Commerce Limited on Google Play continues and you've been charged. Manage your subscriptions
    To help keep your subscription active, add a backup payment method.
    Order number: SOP.1234-5678-9012-34567..3
    Order date: 19 Jul 2026 12:12:54 CEST
    Your account: reader@example.com
    Item Price
    100 GB (Cloudbox) (by Cloudbox LLC) 19,99 €
    Auto-renewing subscription
    Total: 19,99 €
    (Includes VAT of 3,60 €)
    Payment method:
    Visa-1234
    Google Commerce Limited, Example Street 1, Dublin 4 Ireland
    Withdrawal rights: Please find information on the right of withdrawal in the attached Terms of Service.
    Legal guarantee: A legal guarantee of conformity applies to digital content and services.
    Refunds: If your purchase doesn't work properly or isn't as described, you can request a refund on the Google Play website.
    By subscribing, you authorise us to charge you the subscription cost (as described above) automatically until cancelled. Learn how to cancel. Keep this for your records.
    View the Google Play Refund Policy and the Terms of Service.
    """

    @Test(arguments: [false, true])
    func anEEAOrderReceiptWithItsLegalFooterIsAPayment(splitRows: Bool) throws {
        let body = splitRows ? Self.eeaReceipt.replacingOccurrences(of: "(by Cloudbox LLC) 19,99 €", with: "(by Cloudbox LLC)\n19,99 €")
            .replacingOccurrences(of: "Item Price", with: "Item\nPrice") : Self.eeaReceipt
        let receipt = try #require(parse(body, subject: "Your Google Play Order Receipt from 19 Jul 2026"))
        #expect(receipt.kind == .payment && receipt.amount == Decimal(string: "19.99") && receipt.currency == "EUR")
        #expect(receipt.plan == "100 GB (Cloudbox)")
        let evidence = MailExtraction.evidence(from: receipt, message: BillingMessage(subject: "Your Google Play Order Receipt from 19 Jul 2026",
            sender: "Google Play <googleplay-noreply@google.com>", body: body, source: ""), messageID: "g1")
        #expect(evidence.kind == .charge && evidence.merchant.name == "Cloudbox" && evidence.product == "100 GB" && evidence.channel == .googlePlay)
    }

    @Test func theItalianEEAOrderReceiptIsAPayment() throws {
        let receipt = try #require(parse("""
        Google Play
        Grazie
        Il tuo abbonamento di Google Commerce Limited su Google Play continua e ti è stato addebitato l'importo. Gestisci i tuoi abbonamenti
        Per mantenere attivo l'abbonamento, aggiungi un metodo di pagamento di riserva.
        Numero ordine: SOP.1234-5678-9012-34567..4
        Data ordine: 19 lug 2026 12:12:54 CEST
        Il tuo account: lettore@example.com
        Articolo Prezzo
        100 GB (Cloudbox) (di Cloudbox LLC) 19,99 €
        Abbonamento con rinnovo automatico
        Totale: 19,99 €
        (IVA inclusa di 3,60 €)
        Metodo di pagamento:
        Visa-1234
        Diritto di recesso: trovi le informazioni sul diritto di recesso nei Termini di servizio allegati.
        Rimborsi: se l'acquisto non funziona correttamente puoi richiedere un rimborso sul sito web di Google Play.
        Abbonandoti, ci autorizzi ad addebitarti automaticamente il costo dell'abbonamento fino all'annullamento. Scopri come annullare.
        Consulta le Norme sui rimborsi di Google Play e i Termini di servizio.
        """, subject: "Ricevuta del tuo ordine Google Play del 19 lug 2026"))
        #expect(receipt.kind == .payment && receipt.amount == Decimal(string: "19.99") && receipt.plan == "100 GB (Cloudbox)")
    }

    @Test func theEEAOrderReceiptAsGmailDeliversItHTMLAndPlainSections() throws {
        let html = """
        <html><body><table><tr><td><img alt="Google Play"></td></tr>
        <tr><td><h1>Thank you</h1></td></tr>
        <tr><td>Your subscription from Google Commerce Limited on Google Play continues and you&#39;ve been charged. <a href="https://play.google.com/store/account/subscriptions">Manage your subscriptions</a></td></tr>
        <tr><td>To help keep your subscription active, add a backup payment method.</td></tr>
        <tr><td>Order number: SOP.1234-5678-9012-34567..3</td></tr><tr><td>Order date: 19 Jul 2026 12:12:54 CEST</td></tr>
        <tr><td>Your account: reader@example.com</td></tr>
        <tr><td><table><tr><th>Item</th><th>Price</th></tr>
        <tr><td>100 GB (Cloudbox) (by Cloudbox LLC)</td><td>19,99&nbsp;&euro;</td></tr>
        <tr><td>Auto-renewing subscription</td><td></td></tr></table></td></tr>
        <tr><td>Total: 19,99&nbsp;&euro;</td></tr><tr><td>(Includes VAT of 3,60&nbsp;&euro;)</td></tr>
        <tr><td>Payment method:</td></tr><tr><td>Visa-1234</td></tr>
        <tr><td>Withdrawal rights: Please find information on the right of withdrawal in the attached Terms of Service. Legal guarantee: a legal guarantee applies. Refunds: If your purchase doesn&#39;t work properly, you can request a refund on the Google Play website. By subscribing, you authorise us to charge you the subscription cost (as described above) automatically until cancelled. Learn how to cancel. Keep this for your records.</td></tr>
        <tr><td>View the Google Play Refund Policy and the Terms of Service.</td></tr></table></body></html>
        """
        let message = BillingMessage(subject: "Your Google Play Order Receipt from 19 Jul 2026", sender: "Google Play <googleplay-noreply@google.com>",
                                     body: Self.eeaReceipt, source: "", receiptSections: [Self.eeaReceipt, html])
        let receipt = try #require(PlayReceipt.parse(message, date: eventDate))
        #expect(receipt.kind == .payment && receipt.amount == Decimal(string: "19.99"))
        let htmlOnly = BillingMessage(subject: message.subject, sender: message.sender, body: html, source: "", receiptSections: [html])
        let fromHTML = try #require(PlayReceipt.parse(htmlOnly, date: eventDate))
        #expect(fromHTML.kind == .payment && fromHTML.amount == Decimal(string: "19.99") && fromHTML.plan == "100 GB (Cloudbox)")
    }

    @Test func theOrderNumberWithAndWithoutItsSuffixIsOneOrder() async throws {
        let body = Self.eeaReceipt + "\nOrder SOP.1234-5678-9012-34567 in your order history."
        let found = try await MailExtraction.evidence(in: BillingMessage(subject: "Your Google Play Order Receipt from 19 Jul 2026",
            sender: "Google Play <googleplay-noreply@google.com>", body: body, source: ""), date: eventDate, messageID: "g2")
        #expect(found.count == 1 && found.first?.kind == .charge && found.first?.amount == Decimal(string: "19.99"))
        #expect(found.first?.merchant.name == "Cloudbox" && found.first?.product == "100 GB" && found.first?.reference == "SOP.1234-5678-9012-34567..3")
    }

    // MARK: Round 8: the receipt as the Gmail reader hands it over (plain part + rendered HTML part)

    /// Synthetic: the plain-text part, then the HTML part rendered to text with every table cell on its own line.
    static let readerPlain = "Google Play\n\nThank you\n\nYour subscription from Google Commerce Limited on Google Play continues and\nyou've been charged. Manage your subscriptions\n\nTo help keep your subscription active, add a backup payment method.\n\nAdd backup\n\nOrder number: SOP.1234-5678-9012-34567..3\nOrder date: 19 Jul 2026 12:12:54 CEST\nYour account: reader@example.com\n\nItem Price\n\n100 GB (Cloudbox) (by Cloudbox LLC) 19,99 €\n\nAuto-renewing subscription\n\nTotal: 19,99 €\n\n(Includes VAT of 3,60 €)\n\nPayment method:\n\nVisa-1234\n\nGoogle Commerce Limited\nGordon House\nBarrow Street\nDublin 4\nIreland\n\nWithdrawal rights: Please find information on the right of withdrawal in\nthe attached Terms of Service.\n\nRefunds: If your purchase doesn't work properly or doesn't match its\ndescription on Google Play, you can request a refund on the Google Play\nwebsite.\n\nBy subscribing, you authorise us to charge you the subscription cost (as\ndescribed above) automatically, charged to the payment method provided\nuntil cancelled. Learn how to cancel. Keep this for your records.\n\nView the Google Play Refund Policy and the Terms of Service."
    static let readerRendered = " \n \n\n\n\n\n   \n\n\n\n\n\n\n\nThank you\n\n\n\n\n\nYour subscription from Google Commerce Limited on Google Play continues and you've been charged.  Manage your subscriptions \n\n\n\nTo help keep your subscription active, add a backup payment method.\n\n\n\n\n \nAdd backup  \n\n\n\n \n\n\n\n\n\n \nOrder number:   SOP.1234-5678-9012-34567..3\n\n \nOrder date:   19 Jul 2026 12:12:54 CEST\n\n \nYour account:  reader@example.com\n\n\n\n\n\n\n\n\n\n  \n \n \n\n\n \nItem  \n \nPrice  \n\n\n \n \n\n\n\n \n\n\n\n\n \n \n \n100 GB (Cloudbox)\n \n(by Cloudbox LLC)\n   \n \n \n \n19,99 €\n   \n \n\n\n\n\n \nAuto-renewing subscription  \n  \n\n\n\n \n\n\n\n \n\n\n \n Total :  \n 19,99 € \n \n \n\n\n\n\n (Includes VAT of 3,60 €) \n\n\n \n\n\n\n \n\n\n \nPayment method:  \n \n \n \n\n\n \nVisa-1234\n \n\n\n \n \n \n\n\n \n\n\n\n\n\n\nGoogle Commerce Limited\n\n\nGordon House\n\n\nDublin 4\n\n\nIreland\n\n\n\n\n Withdrawal rights:  Please find information on the right of withdrawal in the attached Terms of Service.\n\n\n\n Refunds:  If your purchase doesn’t work properly or doesn’t match its description on Google Play, you can  request a refund on the Google Play website .\n\n\n\n\n\nBy subscribing, you authorise us to charge you the subscription cost (as described above) automatically, charged to the payment method provided until cancelled.  Learn how to cancel . Keep this for your records.\n\n\n\n\n\n\nView the Google Play  Refund Policy  and the  Terms of Service .\n\n\n\n\n\n \n \n"
    static let readerPlainIT = "Google Play\n\nGrazie\n\nIl tuo abbonamento di Google Commerce Limited su Google Play continua e ti è stato addebitato l'importo. Gestisci i tuoi abbonamenti\n\nPer mantenere attivo l'abbonamento, aggiungi un metodo di pagamento di riserva.\n\nAggiungi\n\nNumero ordine: SOP.1234-5678-9012-34567..3\nData ordine: 19 lug 2026 12:12:54 CEST\nIl tuo account: reader@example.com\n\nArticolo Prezzo\n\n200 GB (Nuvolino) (di Nuvolino Srl) 29,99 €\n\nAbbonamento con rinnovo automatico\n\nTotale: 29,99 €\n\n(IVA inclusa di 5,41 €)\n\nMetodo di pagamento:\n\nVisa-1234\n\nGoogle Commerce Limited\nGordon House\nBarrow Street\nDublin 4\nIreland\n\nWithdrawal rights: Please find information on the right of withdrawal in\nthe attached Terms of Service.\n\nRefunds: If your purchase doesn't work properly or doesn't match its\ndescription on Google Play, you can request a refund on the Google Play\nwebsite.\n\nBy subscribing, you authorise us to charge you the subscription cost (as\ndescribed above) automatically, charged to the payment method provided\nuntil cancelled. Learn how to cancel. Keep this for your records.\n\nView the Google Play Refund Policy and the Terms of Service."
    static let readerRenderedIT = " \n \n\n\n\n\n   \n\n\n\n\n\n\n\nGrazie\n\n\n\n\n\nIl tuo abbonamento di Google Commerce Limited su Google Play continua e ti è stato addebitato l'importo.  Gestisci i tuoi abbonamenti \n\n\n\nPer mantenere attivo l'abbonamento, aggiungi un metodo di pagamento di riserva.\n\n\n\n\n \nAggiungi  \n\n\n\n \n\n\n\n\n\n \nNumero ordine:   SOP.1234-5678-9012-34567..3\n\n \nData ordine:   19 lug 2026 12:12:54 CEST\n\n \nIl tuo account:  reader@example.com\n\n\n\n\n\n\n\n\n\n  \n \n \n\n\n \nArticolo  \n \nPrezzo  \n\n\n \n \n\n\n\n \n\n\n\n\n \n \n \n200 GB (Nuvolino)\n \n(di Nuvolino Srl)\n   \n \n \n \n29,99 €\n   \n \n\n\n\n\n \nAbbonamento con rinnovo automatico  \n  \n\n\n\n \n\n\n\n \n\n\n \n Totale :  \n 29,99 € \n \n \n\n\n\n\n (IVA inclusa di 5,41 €) \n\n\n \n\n\n\n \n\n\n \nMetodo di pagamento:  \n \n \n \n\n\n \nVisa-1234\n \n\n\n \n \n \n\n\n \n\n\n\n\n\n\nGoogle Commerce Limited\n\n\nGordon House\n\n\nDublin 4\n\n\nIreland\n\n\n\n\n Withdrawal rights:  Please find information on the right of withdrawal in the attached Terms of Service.\n\n\n\n Refunds:  If your purchase doesn’t work properly or doesn’t match its description on Google Play, you can  request a refund on the Google Play website .\n\n\n\n\n\nBy subscribing, you authorise us to charge you the subscription cost (as described above) automatically, charged to the payment method provided until cancelled.  Learn how to cancel . Keep this for your records.\n\n\n\n\n\n\nView the Google Play  Refund Policy  and the  Terms of Service .\n\n\n\n\n\n \n \n"

    @Test func theReceiptAsTheReaderJoinsItsTwoPartsIsOneCharge() async throws {
        for (subject, plain, rendered, merchant, product, amount) in [
            ("Your Google Play Order Receipt from 19 Jul 2026", Self.readerPlain, Self.readerRendered, "Cloudbox", "100 GB", "19.99"),
            ("Ricevuta dell'ordine Google Play del 19 lug 2026", Self.readerPlainIT, Self.readerRenderedIT, "Nuvolino", "200 GB", "29.99")
        ] {
            let message = BillingMessage(subject: subject, sender: "Google Play <googleplay-noreply@google.com>",
                                         body: plain + "\n" + rendered, source: "", receiptSections: [plain, rendered])
            let found = try await MailExtraction.evidence(in: message, date: eventDate, messageID: "g8")
            #expect(found.count == 1, "\(subject)")
            #expect(found.first?.kind == .charge && found.first?.amount == Decimal(string: amount) && found.first?.currency == "EUR", "\(subject)")
            #expect(found.first?.merchant.name == merchant && found.first?.product == product, "\(subject)")
            // Each half alone, and the joined body without sections, read the same.
            for body in [plain, rendered, plain + "\n" + rendered] {
                let single = BillingMessage(subject: subject, sender: message.sender, body: body, source: "")
                let receipt = PlayReceipt.parse(single, date: eventDate)
                #expect(receipt?.kind == .payment && receipt?.amount == Decimal(string: amount), "\(subject) \(body.count)")
            }
        }
    }

    @Test func sectionsThatDisagreeYieldNothing() {
        let other = Self.readerRendered.replacingOccurrences(of: "19,99 €", with: "24,99 €")
        let message = BillingMessage(subject: "Your Google Play Order Receipt from 19 Jul 2026", sender: "Google Play <googleplay-noreply@google.com>",
                                     body: Self.readerPlain + "\n" + other, source: "", receiptSections: [Self.readerPlain, other])
        #expect(PlayReceipt.parse(message, date: eventDate) == nil)
    }

    @Test func twoItemsInTheRenderedTableAreStillTwoItems() {
        let two = Self.readerRendered.replacingOccurrences(of: "19,99 €\n", with: "19,99 €\n \nPhoto Pack\n \n4,99 €\n")
        let message = BillingMessage(subject: "Your Google Play Order Receipt from 19 Jul 2026", sender: "Google Play <googleplay-noreply@google.com>",
                                     body: two, source: "")
        #expect(PlayReceipt.parse(message, date: eventDate) == nil)
    }

    @Test func aPriceCellWithItsPeriodAfterTheCurrencyStatesTheCycle() throws {
        for (cell, cycle) in [("5,49 €/month", BillingCycle.monthly), ("49,99 €/year", .yearly), ("3,99 €/mese", .monthly),
                              ("29,99 €/anno", .yearly), ("4,99 €/Monat", .monthly), ("39,99 € / Jahr", .yearly)] {
            let payment = try #require(parse("""
            Your subscription from Brightleaf Labs on Google Play continues and you've been charged.
            Order number: GPA.3311-2048-7716-90012..2
            Order date: Dec 2, 2026 9:41 AM CET
            Item Price
            Leafnotes Pro (Leafnotes) (by Brightleaf Labs) \(cell)
            Auto-renewing subscription
            Total: \(cell)
            Payment method: Visa •••• 4821
            """, subject: "Your Google Play Order Receipt from Dec 2, 2026"), "\(cell)")
            #expect(payment.kind == .payment && payment.cycle == cycle, "\(cell)")
        }
    }
}
