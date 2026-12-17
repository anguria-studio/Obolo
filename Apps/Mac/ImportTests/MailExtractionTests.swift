import CoreGraphics
import CoreText
import Foundation
import OboloCore
import Testing
@testable import OboloImport

struct MailExtractionTests {
    private let messageDate = ISO8601DateFormatter().date(from: "2026-03-04T10:00:00Z")!

    private func day(_ date: String) -> Date? {
        ISO8601DateFormatter().date(from: date + "T00:00:00Z")
    }

    private func document(_ body: String, subject: String = "Receipt", sender: String = "Example Cloud <billing@examplecloud.com>") -> MailExtraction.Document {
        MailExtraction.Document(BillingMessage(subject: subject, sender: sender, body: body, source: ""),
                                date: messageDate, messageID: "m1")
    }

    private func brand(_ doc: MailExtraction.Document) -> String { doc.sender.components(separatedBy: " <")[0] }

    private func event(_ merchant: String, _ kind: MailEvidence.Kind, amount: String? = nil, product: String? = nil,
                       currency: String? = nil, cycle: BillingCycle? = nil, next: String? = nil, ends: String? = nil,
                       intro: Bool = false, paid: Bool? = nil) -> MailExtraction.RawEvent {
        MailExtraction.RawEvent(merchant: merchant, product: product, kind: kind, amount: amount, currency: currency,
                                cycle: cycle, nextChargeDate: next, accessEndDate: ends, paid: paid, introductory: intro)
    }

    // MARK: PayPal

    @Test func payPalMessagesBecomeEvidenceWithoutTheModel() async throws {
        let payment = try await MailExtraction.evidence(in: BillingMessage(
            subject: "Receipt for your payment to Example Media", sender: "PayPal <service@paypal.com>",
            body: "You sent an automatic payment of $12.00 USD to Example Media.\nTransaction ID: 39S11111111111111\nBilling agreement ID: B-12ABCDEF",
            source: ""), date: messageDate, messageID: "p1")
        let charge = try #require(payment.first)
        #expect(payment.count == 1 && charge.channel == .payPal && charge.kind == .charge)
        #expect(charge.merchant.name == "Example Media" && charge.amount == 12 && charge.currency == "USD")
        #expect(charge.reference == "39S11111111111111" && charge.subscriptionReference == "B-12ABCDEF")
        #expect(charge.messageID == "p1" && charge.sender.contains("paypal") && !charge.excerpt.isEmpty && !charge.subject.isEmpty)

        let agreement = try await MailExtraction.evidence(in: BillingMessage(
            subject: "Automatic payments", sender: "service@paypal.com",
            body: "You set up automatic payments with Example Media\nBilling agreement ID: B-12ABCDEF", source: ""),
            date: messageDate, messageID: "p2")
        #expect(agreement.map(\.kind) == [.authorization])
        let cancelled = try await MailExtraction.evidence(in: BillingMessage(
            subject: "Automatic payment cancelled", sender: "service@paypal.com",
            body: "Your automatic payment to Example Media has been canceled.", source: ""), date: messageDate, messageID: "p3")
        #expect(cancelled.map(\.kind) == [.cancelled])
        let statement = try await MailExtraction.evidence(in: BillingMessage(
            subject: "Your monthly PayPal statement", sender: "service@paypal.com",
            body: "You sent €10.00 to Example Mobile.", source: ""), date: messageDate, messageID: "p4")
        #expect(statement.isEmpty)
    }

    // MARK: Google Play

    private func play(_ body: String, subject: String) async throws -> [MailEvidence] {
        try await MailExtraction.evidence(in: BillingMessage(subject: subject, sender: "Google Play <googleplay-noreply@google.com>",
                                                             body: body, source: ""), date: messageDate, messageID: "g")
    }

    @Test func playReceiptKeepsTheAppAsMerchantAndTheOrder() async throws {
        let found = try await play("""
        Your subscription from Example Developer on Google Play continues and you've been charged.
        Order number: SOP.1234-5678-9012-34567..4
        Order date: Mar 3, 2026 10:15 AM CET
        Item Price
        200 GB (Example Storage) (by Example Developer) €1.99/month
        Auto-renewing subscription
        Tax: €0.44
        Total: €2.43/month
        Payment method: Revolut (Visa •••• 1234)
        """, subject: "Your Google Play Order Receipt from Mar 3, 2026")
        let charge = try #require(found.first)
        #expect(charge.channel == .googlePlay && charge.kind == .charge)
        #expect(charge.merchant.name == "Example Storage" && charge.product == "200 GB")
        #expect(charge.amount == Decimal(string: "2.43") && charge.currency == "EUR" && charge.statedCycle == .monthly)
        #expect(charge.reference == "SOP.1234-5678-9012-34567..4" && charge.subscriptionReference == "SOP.1234-5678-9012-34567")
        #expect(charge.paymentMethod == "Revolut" && charge.date == day("2026-03-03"))
    }

    /// One subscription seen as an order receipt, a renewal notice and a future-tense cancellation.
    @Test func playSeriesOfOneSubscriptionAllBecomeEvidence() async throws {
        let receipt = try await play("""
        You've made a subscription purchase.
        Order number: GPA.3333-4444-5555-66666
        Item Price
        Example Notes Pro €4.99/month
        Auto-renewing subscription
        Total: €4.99/month
        """, subject: "Your Google Play Order Receipt from Feb 1, 2026")
        let renewal = try await play("Your subscription for Example Notes Pro will renew on April 1, 2026.",
                                     subject: "Your subscription for Example Notes Pro will renew on April 1, 2026")
        let ending = try await play("""
        Your Example Notes Pro subscription will be cancelled on April 1, 2026.
        You can keep using it until then.
        """, subject: "Your Example Notes Pro subscription will be cancelled")
        #expect(receipt.map(\.kind) == [.charge] && renewal.map(\.kind) == [.upcomingCharge] && ending.map(\.kind) == [.cancelled])
        #expect(Set((receipt + renewal + ending).map(\.merchant.key)).count == 1)
        #expect(renewal.first?.nextChargeDate == day("2026-04-01"))
        #expect(ending.first?.accessEnds == day("2026-04-01") && ending.first?.nextChargeDate == nil)

        let italian = try await play("Il tuo abbonamento a Esempio Note verrà annullato il 1 aprile 2026.",
                                     subject: "Il tuo abbonamento verrà annullato")
        #expect(italian.map(\.kind) == [.cancelled] && italian.first?.accessEnds == day("2026-04-01"))
        let threat = PlayReceipt.parse(BillingMessage(subject: "Action required", sender: "googleplay-noreply@google.com",
            body: "Your subscription to Example Notes Pro will be cancelled unless you update your payment method.", source: ""),
            date: messageDate)
        #expect(threat?.kind != .cancelled)
    }

    @Test func everyPlayKindMapsToAnEvidenceKind() async throws {
        #expect(try await play("Payment for Example Plus has failed.", subject: "Google Play").map(\.kind) == [.paymentFailed])
        #expect(try await play("Your subscription to Example Plus is suspended.", subject: "Google Play").map(\.kind) == [.paymentFailed])
        #expect(try await play("Your subscription to Example Plus has been reactivated.", subject: "Google Play").map(\.kind) == [.started])
        #expect(try await play("L'abbonamento a Example Plus è scaduto.", subject: "Google Play").map(\.kind) == [.ended])
        let intro = try await play("""
        Your introductory price for Example Plus is ending.
        You will be charged €39.99/year starting Jan 3, 2027.
        """, subject: "Google Play")
        #expect(intro.map(\.kind) == [.priceChange] && intro.first?.amount == Decimal(string: "39.99"))
        #expect(intro.first?.nextChargeDate == day("2027-01-03"))
        #expect(try await play("We updated the Google Play terms.", subject: "Google Play terms of service update").isEmpty)
    }

    // MARK: Verification

    @Test func aHallucinatedAmountIsDropped() {
        let doc = document("Your Example Cloud Pro plan is active.\nTotal paid: €9.99")
        let found = MailExtraction.verify([event("Example Cloud", .charge, amount: "€12.99")], in: doc)
        #expect(found.first?.amount == nil)
        let real = MailExtraction.verify([event("Example Cloud", .charge, amount: "9.99 €")], in: doc)
        #expect(real.first?.amount == Decimal(string: "9.99") && real.first?.currency == "EUR")
    }

    @Test func taxSubtotalAndBalanceGiveWayToThePrintedTotal() {
        let doc = document("""
        Example Cloud Pro (monthly)
        Subtotal: £15.00
        VAT 20%: £3.00
        Total: £18.00
        Account balance: £40.00
        """)
        for printed in ["£3.00", "£15.00", "£40.00"] {
            let found = MailExtraction.verify([event("Example Cloud", .charge, amount: printed)], in: doc)
            #expect(found.first?.amount == 18 && found.first?.currency == "GBP", "\(printed)")
        }
        #expect(MailExtraction.verify([event("Example Cloud", .charge)], in: doc).first?.amount == 18)
        let italian = document("Imponibile 10,00 €\nIVA 22% 2,20 €\nTotale da pagare 12,20 €")
        #expect(MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "2,20 €")], in: italian).first?.amount == Decimal(string: "12.20"))
    }

    @Test func aPhoneNumberIsNeverAnAmount() {
        let doc = document("Thanks for calling. Our support line is 0800 123 4567.\nYour plan renews monthly.")
        #expect(MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "4567")], in: doc).first?.amount == nil)
    }

    @Test func decimalCommaThousandsAndSymbols() {
        #expect(MailExtraction.decimal("1.234,56") == Decimal(string: "1234.56"))
        #expect(MailExtraction.decimal("1,234.56") == Decimal(string: "1234.56"))
        #expect(MailExtraction.decimal("12,99") == Decimal(string: "12.99"))
        #expect(MailExtraction.decimal("1 234") == 1234)
        #expect(MailExtraction.decimal("29,-") == 29)
        #expect(MailExtraction.decimal("2.350") == 2350)
        let tokens = MailExtraction.moneyTokens(in: "Gesamtbetrag: 1.234,56 € · R$ 21,90 · CHF 12.50 · US$ 5")
        #expect(tokens.map(\.value) == [Decimal(string: "1234.56")!, Decimal(string: "21.9")!, Decimal(string: "12.5")!, 5])
        #expect(tokens.map(\.currency) == ["EUR", "BRL", "CHF", "USD"])
        let doc = document("Gesamtbetrag: 1.234,56 €", subject: "Ihre Rechnung")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "1234,56 EUR")], in: doc).first?.amount == Decimal(string: "1234.56"))
        let dollars = document("Total: $20.00\nCurrency: CAD")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "$20.00", currency: "CAD")], in: dollars).first?.currency == "CAD")
    }

    @Test func merchantMustBePrintedOrComesFromTheSender() {
        let doc = document("Thanks for your payment of €9.99 for Basic Plan (per Subscription).",
                           subject: "Your receipt", sender: "Example Art <billing@exampleart.com>")
        let invented = MailExtraction.verify([event("Imaginary Corp", .charge, amount: "€9.99", product: "Basic Plan (per Subscription)")], in: doc)
        #expect(invented.first?.merchant.name == "Example Art")
        #expect(invented.first?.product == "Basic Plan")
        // A plan reported as the merchant of a direct sender's own receipt is a line item.
        let lineItem = MailExtraction.verify([event("Basic Plan (per Subscription)", .charge, amount: "€9.99",
                                                    product: "Basic Plan (per Subscription)")], in: doc)
        #expect(lineItem.first?.merchant.name == "Example Art" && lineItem.first?.product == "Basic Plan")
        let unprinted = MailExtraction.verify([event("Example Art", .charge, product: "Gold tier")], in: doc)
        #expect(unprinted.first?.product == nil && unprinted.first?.merchant.name == "Example Art")
        let domainOnly = MailExtraction.verify([event("exampleart", .charge)], in: document("Paid €5.00", sender: "billing@exampleart.com"))
        #expect(domainOnly.first?.merchant.name == "exampleart")
    }

    @Test func anIntermediaryIsNeverTheMerchant() {
        let doc = document("""
        Receipt from Example Studio
        $8.00 Paid March 2, 2026
        Pro seat (per month) Qty 1 $8.00
        Amount paid $8.00
        """, subject: "Your receipt from Example Studio #1834-2290", sender: "Example Studio <invoice+statements@stripe.com>")
        #expect(doc.channel == .processor)
        let found = MailExtraction.verify([event("Stripe", .charge, amount: "$8.00", product: "Example Studio")], in: doc)
        #expect(found.first?.merchant.name == "Example Studio" && found.first?.amount == 8 && found.first?.currency == "USD")
        let named = MailExtraction.verify([event("Example Studio", .charge, amount: "$8.00", product: "Pro seat",
                                                 cycle: .monthly)], in: doc)
        #expect(named.first?.merchant.name == "Example Studio" && named.first?.product == "Pro seat" && named.first?.statedCycle == .monthly)
    }

    @Test func datesInEverySupportedLanguage() {
        let cases: [(String, String, String)] = [
            ("en", "April 9, 2026", "2026-04-09"), ("en", "9th April 2026", "2026-04-09"),
            ("it", "9 aprile 2026", "2026-04-09"), ("it", "09/04/2026", "2026-04-09"),
            ("fr", "1er avril 2026", "2026-04-01"), ("fr", "9 avr. 2026", "2026-04-09"),
            ("de", "9. April 2026", "2026-04-09"), ("de", "09.04.2026", "2026-04-09"), ("de", "21. März 2026", "2026-03-21"),
            ("es", "9 de abril de 2026", "2026-04-09"), ("nl", "9 april 2026", "2026-04-09"), ("nl", "31 mrt 2026", "2026-03-31"),
            ("pt", "9 de março de 2026", "2026-03-09"), ("pt", "23-03-2026", "2026-03-23"), ("en", "2026-04-09", "2026-04-09"),
            ("it", "9 aprile", "2026-04-09"), ("es", "1 de enero", "2027-01-01")
        ]
        for (language, raw, expected) in cases {
            let parsed = MailExtraction.parseDate(raw, language: language, monthFirst: false, near: messageDate, future: true)
            #expect(parsed == day(expected), "\(raw)")
        }
        #expect(MailExtraction.parseDate("04/09/2026", language: "en", monthFirst: true, near: messageDate, future: true) == day("2026-04-09"))
    }

    @Test func datesMustBePrintedAndPlausible() {
        let doc = document("Your plan renews on 9 April 2026 for €9.99 per month.", subject: "Renewal reminder")
        let found = MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "€9.99", cycle: .monthly, next: "9 April 2026")], in: doc)
        #expect(found.first?.nextChargeDate == day("2026-04-09") && found.first?.statedCycle == .monthly)
        let computed = MailExtraction.verify([event("Example Cloud", .upcomingCharge, next: "10 May 2026")], in: doc)
        #expect(computed.first?.nextChargeDate == nil)
        let ancient = document("Your plan renews on 9 April 2019.")
        #expect(MailExtraction.verify([event("Example Cloud", .upcomingCharge, next: "9 April 2019")], in: ancient).first?.nextChargeDate == nil)
    }

    @Test func aStatedPeriodMustBePrinted() {
        let doc = document("Example Cloud Pro\nTotal paid: €99.00\nRenews every year.")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "€99.00", cycle: .monthly)], in: doc).first?.statedCycle == .yearly)
        let none = document("Example Cloud order\nTotal paid: €99.00")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "€99.00", cycle: .monthly)], in: none).first?.statedCycle == nil)
        #expect(MailExtraction.cycleCues(in: "29,90 € alle 4 Wochen") == [.everyFourWeeks])
        #expect(MailExtraction.cycleCues(in: "11,99 € par mois") == [.monthly])
        #expect(MailExtraction.cycleCues(in: "83,99 € al año") == [.yearly])
        #expect(MailExtraction.cycleCues(in: "€ 132,00 per maand") == [.monthly])
        #expect(MailExtraction.cycleCues(in: "prima trimestral") == [.quarterly])
    }

    @Test func aMultiItemReceiptKeepsEachItem() {
        let doc = document("""
        App Store
        Bear Pro – Monthly (Automatic Renewal) £2.99
        Day One Premium – Yearly (Automatic Renewal) £34.99
        TOTAL £37.98
        """, subject: "Your receipt from Apple.", sender: "Apple <no_reply@email.apple.com>")
        let found = MailExtraction.verify([
            event("Bear", .charge, amount: "£2.99", product: "Bear Pro", cycle: .monthly),
            event("Day One", .charge, amount: "£34.99", product: "Day One Premium", cycle: .yearly)
        ], in: doc)
        #expect(found.map(\.merchant.name) == ["Bear", "Day One"])
        #expect(found.map(\.amount) == [Decimal(string: "2.99"), Decimal(string: "34.99")])
        #expect(found.map(\.statedCycle) == [.monthly, .yearly] && found.allSatisfy { $0.reference == nil })
    }

    @Test func everyEvidenceCarriesItsSourceAndAShortQuote() {
        let doc = document("Hello\nYour Example Cloud receipt\nTotal paid: €9.99 https://example.com/secret-link\nThanks")
        let found = MailExtraction.verify([event("Example Cloud", .charge, amount: "€9.99")], in: doc)
        let item = found[0]
        #expect(item.messageID == "m1" && item.sender == "Example Cloud <billing@examplecloud.com>" && item.subject == "Receipt")
        #expect(item.excerpt.contains("€9.99") && !item.excerpt.contains("http") && item.excerpt.count <= 320)
    }

    // MARK: Fallback

    @Test func fallbackReadsWhatCanBeEstablishedWithoutTheModel() {
        let receipt = MailExtraction.evidence(for: document("Your Example Cloud plan\nSubtotal €8,26\nMwSt. €1,73\nGesamtbetrag €9,99\nmonatlich",
                                                           subject: "Ihre Rechnung von Example Cloud"), proposed: nil)
        #expect(receipt.map(\.kind) == [.charge] && receipt.first?.amount == Decimal(string: "9.99"))
        #expect(receipt.first?.statedCycle == .monthly && receipt.first?.merchant.name == "Example Cloud")
        let cancelled = MailExtraction.evidence(for: document("Wir bestätigen deine Kündigung.", subject: "Deine Kündigung wurde bestätigt"), proposed: nil)
        #expect(cancelled.map(\.kind) == [.cancelled])
        let failed = MailExtraction.evidence(for: document("Não conseguimos processar o pagamento da sua assinatura de R$ 24,90.",
                                                          subject: "Não conseguimos processar seu pagamento"), proposed: [])
        #expect(failed.map(\.kind) == [.paymentFailed])
        let refund = MailExtraction.evidence(for: document("Importe reembolsado: 59,95 €", subject: "Tu reembolso"), proposed: nil)
        #expect(refund.map(\.kind) == [.refund])
        let newsletter = MailExtraction.evidence(for: document("Ten tips for spring.", subject: "Our spring newsletter"), proposed: nil)
        #expect(newsletter.map(\.kind) == [.other] && newsletter.first?.merchant.name == "Example Cloud")
    }

    @Test func promptIsBoundedAndKeepsTheBillingLines() {
        let filler = (1...200).map { "Paragraph \($0) about our community events and stories." }
        let body = (filler.prefix(100) + ["Total paid: €9.99", "Your plan renews monthly."] + filler.suffix(100) +
                    ["Unsubscribe from these emails"]).joined(separator: "\n")
        let prompt = MailExtraction.prompt(for: document(body), budget: 1500)
        #expect(prompt.count <= 1500 && prompt.contains("Total paid: €9.99") && prompt.contains("renews monthly"))
        #expect(!prompt.contains("Unsubscribe"))
    }

    // MARK: Introductory prices

    @Test func aFirstPeriodPriceAloneIsMarkedIntroductory() {
        let gym = document("Bienvenue chez Example Fitness !\nVotre adhésion démarre le 5 mars 2026.\nPremière période de 4 semaines : 9,99 €",
                           subject: "Bienvenue chez Example Fitness", sender: "Example Fitness <club@examplefitness.fr>")
        let welcome = MailExtraction.verify([event("Example Fitness", .started, amount: "9,99 €")], in: gym)
        #expect(welcome.first?.amount == Decimal(string: "9.99") && welcome.first?.isIntroductoryAmount == true)
        let both = document("Willkommen bei Example Fitness!\nErster Monat: 1,00 €\nDanach 29,90 € monatlich.",
                            subject: "Willkommen", sender: "Example Fitness <club@examplefitness.de>")
        let regular = MailExtraction.verify([event("Example Fitness", .started, amount: "1,00 €", intro: true)], in: both)
        #expect(regular.first?.amount == Decimal(string: "29.90") && regular.first?.isIntroductoryAmount == false)
        let oneLine = document("Your trial is over. You paid $1.00 for the first month, then $9.99/month.", subject: "Your receipt")
        let first = MailExtraction.verify([event("Example Cloud", .charge, amount: "$1.00")], in: oneLine)
        #expect(first.first?.amount == 1 && first.first?.isIntroductoryAmount == true)
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "$9.99")], in: oneLine).first?.isIntroductoryAmount == false)
    }

    @Test func theModelsIntroductoryReadingNeedsSupportNearTheAmount() {
        let promo = document("Grazie per esserti abbonato a Example Cloud.\nPrezzo promozionale riservato ai nuovi clienti\nImporto: 4,99 €",
                             subject: "Benvenuto in Example Cloud")
        #expect(MailExtraction.verify([event("Example Cloud", .started, amount: "4,99 €", intro: true)], in: promo).first?.isIntroductoryAmount == true)
        let plain = document("Gracias por tu pago.\nTotal: 9,99 €", subject: "Tu recibo")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "9,99 €", intro: true)], in: plain).first?.isIntroductoryAmount == false)
        let firstPayment = document("Your first payment of €9.99 per month was received.", subject: "Your receipt")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "€9.99")], in: firstPayment).first?.isIntroductoryAmount == false)
        let renewal = document("Your plan renews on 9 April 2026 for €4.99, your introductory price.", subject: "Renewal reminder")
        #expect(MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "€4.99", intro: true)], in: renewal).first?.isIntroductoryAmount == false)
    }

    // MARK: Two-monthly and half-yearly bills

    @Test func twoMonthlyAndHalfYearlyPeriodsInEveryLanguage() {
        let twoMonthly = ["Bimonthly bill", "billed every two months", "bolletta bimestrale", "ogni 2 mesi", "facture bimestrielle",
                          "tous les deux mois", "zweimonatliche Rechnung", "alle 2 Monate", "factura bimestral", "cada dos meses",
                          "tweemaandelijkse factuur", "elke 2 maanden", "fatura bimestral", "a cada dois meses"]
        for text in twoMonthly { #expect(MailExtraction.cycleCues(in: text) == [.custom(months: 2)], "\(text)") }
        let halfYearly = ["semi-annual plan", "every 6 months", "premio semestrale", "abonnement semestriel", "halbjährlich",
                          "pago semestral", "halfjaarlijks", "elke 6 maanden", "plano semestral", "twice a year"]
        for text in halfYearly { #expect(MailExtraction.cycleCues(in: text) == [.custom(months: 6)], "\(text)") }
        #expect(MailExtraction.cycleCues(in: "monatlich") == [.monthly] && MailExtraction.cycleCues(in: "annuel") == [.yearly])
        let bill = document("Bolletta luce bimestrale\nTotale da pagare: 84,20 €\nScadenza: 9 aprile 2026", subject: "La tua bolletta")
        let found = MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "84,20 €", cycle: .custom(months: 2))], in: bill)
        #expect(found.first?.statedCycle == .custom(months: 2))
    }

    // MARK: App stores and processors

    @Test func aSingleItemStoreReceiptIsNamedAfterTheApp() {
        let doc = document("""
        App Store
        Example Notes
        Example Notes Pro (Monthly)
        Renews 4 April 2026
        £2.99
        TOTAL £2.99
        """, subject: "Your receipt from Apple.", sender: "Apple <no_reply@email.apple.com>")
        #expect(doc.channel == .appStore)
        let fromApple = MailExtraction.verify([event("Apple", .charge, amount: "£2.99", cycle: .monthly)], in: doc)
        #expect(fromApple.first?.merchant.name == "Example Notes Pro" && !MerchantResolver.isUnknown(fromApple[0].merchant))
        let named = MailExtraction.verify([event("Example Notes", .charge, amount: "£2.99", product: "Example Notes Pro")], in: doc)
        #expect(named.first?.merchant.name == "Example Notes" && named.first?.product == "Example Notes Pro")
    }

    @Test func aProcessorReceiptIsTheBusinessNotThePlan() {
        let doc = document("Receipt #2210-4471\nBasic Plan (per Subscription) Qty 1 €12.00\nAmount paid €12.00",
                           subject: "Your receipt from Example Studio #2210-4471", sender: "Example Studio <invoice+statements@stripe.com>")
        let found = MailExtraction.verify([event("Basic Plan", .charge, amount: "€12.00", product: "Basic Plan (per Subscription)")], in: doc)
        #expect(found.first?.merchant.name == "Example Studio" && found.first?.product == "Basic Plan")
        let unnamed = document("Receipt from Example Studio\nAmount paid €12.00", subject: "Your receipt", sender: "Stripe <receipts@stripe.com>")
        #expect(MailExtraction.verify([event("Stripe", .charge, amount: "€12.00")], in: unnamed).first?.merchant.name == "Example Studio")
        #expect(MailExtraction.evidence(for: unnamed, proposed: nil).first?.merchant.name == "Example Studio")
        let anonymous = document("Amount paid €12.00", subject: "Your receipt", sender: "Stripe <receipts@stripe.com>")
        let unknown = MailExtraction.evidence(for: anonymous, proposed: nil)
        #expect(unknown.first.map { MerchantResolver.isUnknown($0.merchant) } == true)
    }

    // MARK: References

    @Test func aReferenceIdentifiesOneBillingEventOnly() {
        let invoice = document("Invoice number INV-2026-0311\nCustomer number 88123\nTotal paid: €9.99", subject: "Your invoice")
        let charge = MailExtraction.verify([event("Example Cloud", .charge, amount: "€9.99")], in: invoice)
        #expect(charge.first?.reference == "INV-2026-0311" && charge.first?.subscriptionReference == nil)
        let reused = document("Numero cliente: 4471203\nFattura n. 4471203\nTotale: 29,90 €", subject: "La tua fattura")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "29,90 €")], in: reused).first?.reference == nil)
        let welcome = document("Welcome to Example Cloud!\nOrder number 55120934\nYour plan: €9.99 per month", subject: "Welcome")
        #expect(MailExtraction.verify([event("Example Cloud", .started, amount: "€9.99")], in: welcome).first?.reference == nil)
        let policy = document("Polizza n. RCA-7731902 rinnovata.\nPremio annuo: 412,50 €\nQuietanza pagata", subject: "Rinnovo polizza auto")
        let renewal = MailExtraction.verify([event("Example Cloud", .charge, amount: "412,50 €")], in: policy)
        #expect(renewal.first?.reference == nil && renewal.first?.subscriptionReference == "RCA-7731902")
        let stripe = document("Subscription ID: sub_1PQ88XZ\nInvoice number 9F3A-0007\nAmount paid $8.00", subject: "Receipt")
        let paid = MailExtraction.verify([event("Example Cloud", .charge, amount: "$8.00")], in: stripe)
        #expect(paid.first?.reference == "9F3A-0007" && paid.first?.subscriptionReference == "sub_1PQ88XZ")
    }

    // MARK: Notices that are not payments

    @Test func expiryWarningsReminderSubjectsAndDuplicateProposals() {
        let warning = document("Il tuo abbonamento scadrà il 16 dicembre 2026.\nRinnova ora: un anno a 89,00 €.",
                               subject: "Il tuo abbonamento scadrà fra 2 settimane")
        // Round 8: an expiry ahead with a renewal price is the upcoming renewal, on the expiry date.
        let renewal = MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "89,00 €", cycle: .yearly)], in: warning).first
        #expect(renewal?.kind == .upcomingCharge && renewal?.amount == 89 && renewal?.nextChargeDate == day("2026-12-16"))
        let automatic = document("Your plan will expire on 9 April 2026 and renew automatically for €9.99. Renew now to switch plans.",
                                 subject: "Renewal reminder")
        #expect(MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "€9.99")], in: automatic).first?.kind == .upcomingCharge)
        let starts = document("Deine kostenlose Testphase endet am 7. März 2026.\nDanach zahlst du 53,70 € alle 6 Monate.",
                              subject: "Dein Abo startet in 3 Tagen")
        let reminder = MailExtraction.verify([event("Example Cloud", .started, amount: "53,70 €")], in: starts)
        #expect(reminder.first?.kind == .upcomingCharge && reminder.first?.statedCycle == .custom(months: 6))
        let line = document("Importo: 32,90 €\nAddebito su conto corrente il 09/12/2026.", subject: "Fattura linea fissa - scadenza 09/12/2026")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "32,90 €")], in: line).first?.kind == .upcomingCharge)
        let instalment = document("Vanaf 1 april 2026 betaal je € 132,00 per maand.", subject: "Je nieuwe termijnbedrag")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "€ 132,00")], in: instalment).first?.kind == .priceChange)
        let repeated = document("Fattura linea fissa\nImporto da pagare: 29,90 €\nPeriodicità: mensile", subject: "La tua fattura")
        let same = MailExtraction.verify(Array(repeating: event("Example Cloud", .upcomingCharge, amount: "29,90 €", product: "linea fissa",
                                                                cycle: .monthly), count: 3), in: repeated)
        #expect(same.map(\.merchant.name) == ["Example Cloud"])
    }

    // MARK: Round 3: offers, unit prices, trials, totals, durations, products

    @Test func anInvitationToBuyIsNeverABillingEvent() {
        let french = document("Passez à Premium : seulement 5,99 €/mois au lieu de 9,99 €.\nOffre valable jusqu'à dimanche.\nVous recevez cette newsletter car vous êtes inscrit.",
                              subject: "Une offre pour vous")
        let offer = MailExtraction.verify([event("Example Cloud", .started, amount: "5,99 €", cycle: .monthly)], in: french)
        #expect(offer.first?.kind == .other && offer.first?.amount == nil && offer.first?.statedCycle == nil)
        let german = document("Jetzt upgraden: Pro für nur 3,99 € im Monat.\nDu erhältst diesen Newsletter, weil du dich angemeldet hast.",
                              subject: "Mehr aus Example Cloud herausholen")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "3,99 €")], in: german).first?.kind == .other)
        let winBack = document("We miss you! Come back to Example Cloud and get 50% off: now $4.99/month.", subject: "We miss you")
        #expect(MailExtraction.verify([event("Example Cloud", .started, amount: "$4.99")], in: winBack).first?.kind == .other)
        let spanish = document("Hazte Premium por solo 6,99 €/mes. ¡No te lo pierdas!", subject: "Hazte Premium")
        #expect(MailExtraction.evidence(for: spanish, proposed: nil).first?.kind == .other)
        let welcome = document("Benvenuto in Example Cloud! Il tuo abbonamento Base è attivo: 4,99 € al mese.\nPassa a Premium: solo 9,99 € al mese.",
                               subject: "Benvenuto in Example Cloud")
        for proposed in ["4,99 €", "9,99 €"] {
            let found = MailExtraction.verify([event("Example Cloud", .started, amount: proposed)], in: welcome)
            #expect(found.first?.kind == .started && found.first?.amount == Decimal(string: "4.99") && found.first?.statedCycle == .monthly)
        }
    }

    @Test func unitRatesAreNeverAmountsAndDatesOnlyWhereTheyMeanSomething() {
        #expect(MailExtraction.decimal("0,142") == Decimal(string: "0.142") && MailExtraction.decimal("1.299") == 1299)
        let energy = document("Dal 1 febbraio 2027 il prezzo dell'energia sarà 0,142 €/kWh.", subject: "Aggiornamento condizioni economiche")
        let rate = MailExtraction.verify([event("Example Cloud", .priceChange, amount: "0,142 €", next: "1 febbraio 2027", ends: "31 gennaio 2027")], in: energy)
        #expect(rate.first?.amount == nil && rate.first?.accessEnds == nil)
        let data = document("Extra data: €2.00 per GB\nYour plan: €15.00 per month\nTotal due: €15.00", subject: "Your bill")
        #expect(MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "€2.00")], in: data).first?.amount != 2)
        let rates = document("Vanaf 1 februari 2027 kost extra data € 0,02 per MB.", subject: "Nieuwe tarieven")
        let tariff = MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "€ 0,02", next: "1 februari 2027")], in: rates)
        #expect(tariff.first?.kind == .other && tariff.first?.amount == nil)
        let subCent = MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "€ 0,012")],
                                            in: document("Vanaf 1 februari 2027 kost extra data € 0,012 per MB.", subject: "Nieuwe tarieven"))
        #expect(subCent.first?.kind == .other && subCent.first?.amount == nil)
        let domain = document("Your domain example-garden.net renews on 20 March 2026 for $14.99 per year.", subject: "Renewal reminder")
        #expect(MailExtraction.verify([event("Example Cloud", .upcomingCharge, amount: "$14.99")], in: domain).first?.amount == Decimal(string: "14.99"))
        let rental = document("Workstation — 3 hours × €1.50\nTotal paid €4.50", subject: "Receipt")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "€1.50")], in: rental).first?.amount == Decimal(string: "4.50"))
        let started = document("Welcome! Your plan renews on 9 April 2026 for €9.99 per month.", subject: "Welcome")
        let welcome = MailExtraction.verify([event("Example Cloud", .started, amount: "€9.99", next: "9 April 2026", ends: "9 April 2026")], in: started)
        #expect(welcome.first?.nextChargeDate == day("2026-04-09") && welcome.first?.accessEnds == nil)
        let cancelled = document("Your subscription is cancelled. You keep access until 9 April 2026.", subject: "Subscription cancelled")
        let ends = MailExtraction.verify([event("Example Cloud", .cancelled, next: "9 April 2026", ends: "9 April 2026")], in: cancelled)
        #expect(ends.first?.accessEnds == day("2026-04-09") && ends.first?.nextChargeDate == nil)
    }

    @Test func thePriceAfterATrialIsRegularAndTheFirstChargeDateIsKept() {
        let spanish = document("Tu prueba gratuita ha comenzado.\nDespués de la prueba gratuita, 8,99 € al mes.\nEl primer cargo se realizará el 4 de abril de 2026.",
                               subject: "Bienvenido a Example Cloud")
        let es = MailExtraction.verify([event("Example Cloud", .started, amount: "8,99 €", intro: true)], in: spanish)
        #expect(es.first?.isIntroductoryAmount == false && es.first?.nextChargeDate == day("2026-04-04") && es.first?.statedCycle == .monthly)
        let dutch = document("Welkom! Na je proefperiode betaal je € 7,99 per maand.\nDe eerste afschrijving is op 4 april 2026.", subject: "Welkom bij Example Cloud")
        let nl = MailExtraction.verify([event("Example Cloud", .started, amount: "€ 7,99")], in: dutch)
        #expect(nl.first?.isIntroductoryAmount == false && nl.first?.nextChargeDate == day("2026-04-04"))
        let english = document("Welcome! Once your free trial ends, you'll pay $6.99/month.", subject: "Welcome")
        #expect(MailExtraction.verify([event("Example Cloud", .started, amount: "$6.99")], in: english).first?.isIntroductoryAmount == false)
    }

    @Test func thePrintedTotalBeatsALineItem() {
        let french = document("Votre commande n° 4471 est confirmée.\n3 × Savon 14,70 €\nLivraison 5,90 €\nTotal TTC 20,60 €", subject: "Votre commande")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "14,70 €")], in: french).first?.amount == Decimal(string: "20.60"))
        let twoEvents = MailExtraction.verify([event("Example Cloud", .charge, amount: "14,70 €", product: "Savon"),
                                               event("Example Cloud", .charge, amount: "5,90 €", product: "Livraison")], in: french)
        #expect(twoEvents.map(\.amount) == [Decimal(string: "20.60")])
        let german = document("Ihre Bestellung 55120\nKaffee 2 Stück 18,00 €\nVersand 3,90 €\nGesamtbetrag 21,90 €", subject: "Bestellbestätigung")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "18,00 €")], in: german).first?.amount == Decimal(string: "21.90"))
    }

    @Test func durationsAndServicePeriodsStateTheCycle() {
        #expect(MailExtraction.cycleCues(in: "Il servizio è stato rinnovato per 12 mesi: 59,00 €") == [.yearly])
        #expect(MailExtraction.cycleCues(in: "Ihr Vertrag wurde für 12 Monate verlängert.") == [.yearly])
        #expect(MailExtraction.cycleCues(in: "Renovado por 3 meses") == [.quarterly])
        #expect(MailExtraction.cycleCues(in: "pour 6 mois : 54,00 €") == [.custom(months: 6)])
        #expect(MailExtraction.cycleCues(in: "Mindestlaufzeit für 12 Monate\n19,99 € monatlich") == [.monthly])
        #expect(MailExtraction.cycleCues(in: "12-month commitment, billed monthly") == [.monthly])
        #expect(MailExtraction.cycleCues(in: "durata minima di 52 settimane") == [])
        #expect(MailExtraction.cycleCues(in: "gratis per 3 mesi") == [])
        #expect(MailExtraction.moneyTokens(in: "4,99 € al mese").first?.hasMarker == true)
        let monthly = document("Team plan  Jan 5 – Feb 5, 2026  $40.00\nAmount paid $40.00", subject: "Receipt")
        #expect(MailExtraction.servicePeriodCues(in: monthly) == [.monthly])
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "$40.00")], in: monthly).first?.statedCycle == .monthly)
        #expect(MailExtraction.servicePeriodCues(in: document("Zeitraum 01.01.2026 - 31.12.2026 Gesamtbetrag 120,00 €")) == [.yearly])
        #expect(MailExtraction.servicePeriodCues(in: document("Periodo: 20/09/2026 - 19/11/2026")) == [])
        #expect(MailExtraction.servicePeriodCues(in: document("du 3 mars au 2 avril 2026 : 12,00 €")) == [.monthly])
    }

    @Test func productsAreDistinctiveOrNil() {
        #expect(MailExtraction.productName("Abbonamento: Comfort") == "Comfort")
        #expect(MailExtraction.productName("solo") == nil && MailExtraction.productName("abonnement") == nil)
        #expect(MailExtraction.productName("polizza auto") == nil && MailExtraction.productName("Nuova tessera socio") == nil)
        #expect(MailExtraction.productName("Workstation XL — 3 hours × €1.50") == "Workstation XL")
        #expect(MailExtraction.productName("Premium") == "Premium" && MailExtraction.productName("Family Plan x2") == "Family Plan")
        #expect(MailExtraction.productName("Pro seat (per month)") == "Pro seat")
    }

    // MARK: Structured receipts without the model

    @Test func aPlanChangeReceiptKeepsTheNewPlanAndNamesTheOldOne() throws {
        let body = """
        Receipt from Example Draw
        Receipt #4410-2291
        Unused time on Starter plan after Mar 4, 2026   -€4.00
        Studio plan   Qty 1   €18.00
        Mar 4 – Apr 4, 2026
        Subtotal €14.00
        Amount paid €14.00
        """
        let facts = try #require(MailReceiptFacts.extract(in: body, subject: "Your receipt from Example Draw", sender: "Example Draw <billing@exampledraw.com>",
                                                           date: messageDate))
        #expect(facts.name == "Studio plan" && facts.previousPlan == "Starter plan" && facts.isAdjusted)
        #expect(facts.amountPaid == 14 && facts.currency == "EUR" && facts.cycle == .monthly && facts.isSubscriptionReceipt)
        let fallback = MailExtraction.evidence(for: document(body, subject: "Your receipt from Example Draw",
                                                             sender: "Example Draw <billing@exampledraw.com>"), proposed: nil)
        #expect(fallback.first?.kind == .charge && fallback.first?.product == "Studio plan" && fallback.first?.amount == 14)
        #expect(fallback.first?.merchant.name == "Example Draw")
        let same = "Remaining time on Studio plan after Mar 4, 2026   -€2.00\nStudio plan   Qty 1   €18.00\nAmount paid €16.00"
        #expect(MailReceiptFacts.extract(in: same, subject: "Receipt", sender: "billing@exampledraw.com", date: messageDate)?.previousPlan == nil)
    }


    // MARK: Round 4: bookings, stated cycles, joined digits, failures, notices, the reader's name

    @Test func aBookingIsNeverASubscription() {
        let train = document("""
        Prenotazione confermata
        Treno 9512 Milano – Roma, 14 marzo 2026, 2 adulti
        Totale pagato: 89,80 €
        Ogni mese scopri le nostre offerte nella newsletter mensile.
        """, subject: "La tua prenotazione Ferrovia Lumen", sender: "Ferrovia Lumen <biglietti@ferrovialumen.example>")
        for proposal in [event("Ferrovia Lumen", .started, amount: "89,80 €", cycle: .monthly),
                         event("Ferrovia Lumen", .charge, amount: "89,80 €", cycle: .monthly, paid: true)] {
            let found = MailExtraction.verify([proposal], in: train)
            #expect(found.first?.kind == .charge && found.first?.amount == Decimal(string: "89.80") && found.first?.statedCycle == nil)
        }
        let hotel = document("Booking confirmation 55-1209\nNordhaven Harbour Hotel, 2 nights\nTotal €240.00, pay at the property.",
                             subject: "Your booking is confirmed", sender: "Nordhaven Hotels <stay@nordhaven.example>")
        for kind in [MailEvidence.Kind.started, .upcomingCharge] {
            #expect(MailExtraction.verify([event("Nordhaven Hotels", kind, amount: "€240.00", cycle: .yearly)], in: hotel).first?.kind == .other)
        }
        let flight = document("Ihre Buchung ist bestätigt.\nFlug VA 310 am 12. April 2026\nBezahlt: 312,40 €",
                              subject: "Buchungsbestätigung", sender: "Velora Air <buchung@veloraair.example>")
        #expect(MailExtraction.verify([event("Velora Air", .started, amount: "312,40 €")], in: flight).first?.kind == .charge)
        // A travel company's real yearly membership is still a start.
        let club = document("Welcome to Velora Club Gold.\nYour membership costs €99.00 per year and renews automatically on 4 March 2027.",
                            subject: "Your Velora Club membership", sender: "Velora Air <club@veloraair.example>")
        let member = MailExtraction.verify([event("Velora Air", .started, amount: "€99.00", cycle: .yearly)], in: club)
        #expect(member.first?.kind == .started && member.first?.statedCycle == .yearly && member.first?.amount == 99)
        // Without any subscription wording or recurring price, a "welcome" with a price is a one-off purchase.
        let course = document("Welcome to the pottery workshop!\nYou paid €45.00 for Saturday's session.", subject: "Welcome")
        #expect(MailExtraction.verify([event("Example Cloud", .started, amount: "€45.00")], in: course).first?.kind == .charge)
    }

    @Test func aCycleIsStatedOnlyWhereTheBillingIs() {
        let instalments = document("Order 4471 confirmed\nTotal paid €300.00\nYou chose to pay in 3 monthly instalments of €100.00.",
                                   subject: "Your receipt")
        let paid = MailExtraction.verify([event("Example Cloud", .charge, amount: "€300.00", cycle: .monthly)], in: instalments)
        #expect(paid.first?.statedCycle == nil && paid.first?.amount == 300)
        let unrelated = document("Thanks for your payment of €59.00.\nRead our monthly newsletter for tips.", subject: "Payment received")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "€59.00", cycle: .monthly)], in: unrelated).first?.statedCycle == nil)
        let monthName = document("Ricevuta del 4 marzo 2026\nTotale pagato: 18,00 €", subject: "Ricevuta")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "18,00 €", cycle: .monthly)], in: monthName).first?.statedCycle == nil)
        #expect(MailExtraction.isInstalment("Paga in 3 rate mensili senza interessi") && MailExtraction.isInstalment("payez en 3 fois"))
        // A domain paid today that expires a year from now was paid for a year.
        let domain = document("Domain registration\nkestrel-garden.io - expires on 2027-03-04\nTotal paid: €32.00",
                              subject: "Your receipt", sender: "Kestrel Domains <billing@kestreldomains.example>")
        #expect(MailExtraction.verify([event("Kestrel Domains", .charge, amount: "€32.00")], in: domain).first?.statedCycle == .yearly)
        let monthPass = document("Parking pass paid: €40.00\nValid until 4 April 2026", subject: "Receipt")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "€40.00")], in: monthPass).first?.statedCycle == .monthly)
        let card = document("Total paid: €32.00\nCard expires 2027-03-04", subject: "Receipt")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "€32.00")], in: card).first?.statedCycle == nil)
    }

    @Test func digitGroupsAreNeverJoinedAcrossAGap() {
        #expect(MailExtraction.moneyTokens(in: "780,00 02").map(\.value) == [Decimal(string: "780.00")!])
        #expect(MailExtraction.moneyTokens(in: "Totale 780,00 € 2 adulti").map(\.value) == [Decimal(string: "780.00")!])
        #expect(MailExtraction.moneyTokens(in: "Biglietti 78 000,02").map(\.value) == [Decimal(string: "0.02")!])
        #expect(MailExtraction.moneyTokens(in: "Gesamt 1 234,50 €").map(\.value) == [Decimal(string: "1234.50")!])
        #expect(MailExtraction.moneyTokens(in: "Total 1\u{202F}234,50 €").map(\.value) == [Decimal(string: "1234.50")!])
        #expect(MailExtraction.moneyTokens(in: "Posto 12 340,00 €").map(\.value) == [Decimal(string: "12340.00")!])
        #expect(MailExtraction.moneyTokens(in: "Seats 4 12 300,00 €").map(\.value) == [Decimal(string: "12300.00")!] ||
                MailExtraction.moneyTokens(in: "Seats 4 12 300,00 €").map(\.value) == [Decimal(string: "300.00")!])
        let cells = document("<table><tr><td>Volo</td><td>78</td><td>000,02</td></tr><tr><td>Totale pagato</td><td>780,02 €</td></tr></table>",
                             subject: "Ricevuta", sender: "Velora Air <info@veloraair.example>")
        let found = MailExtraction.verify([event("Velora Air", .charge, amount: "78 000,02 €")], in: cells)
        #expect(found.first?.amount == Decimal(string: "780.02"))
        let labelled = document("Passeggeri 2\nTariffa 390,00 €\nTotale pagato 780,00 €", subject: "Ricevuta")
        #expect(MailExtraction.verify([event("Example Cloud", .charge, amount: "390,00 €")], in: labelled).first?.amount == 780)
    }

    @Test func aFailedTransferIsNotASubscriptionFailure() {
        let transfer = document("Il tuo bonifico di 250,00 € a Giulia Neri non è andato a buon fine.", subject: "Pagamento non riuscito",
                                sender: "Banca Tallis <avvisi@bancatallis.example>")
        #expect(MailExtraction.verify([event("Banca Tallis", .paymentFailed, amount: "250,00 €")], in: transfer).first?.kind == .other)
        #expect(MailExtraction.evidence(for: transfer, proposed: nil).first?.kind == .other)
        let order = document("We couldn't process the payment for order 7781 (€64.00). Please update your card.", subject: "Payment failed")
        #expect(MailExtraction.verify([event("Example Cloud", .paymentFailed, amount: "€64.00")], in: order).first?.kind == .other)
        let plan = document("We couldn't charge your card for your Brightwell membership (€39.00 monthly).", subject: "Payment failed",
                            sender: "Brightwell Gym <billing@brightwell.example>")
        let failed = MailExtraction.verify([event("Brightwell Gym", .paymentFailed, amount: "€39.00")], in: plan)
        #expect(failed.first?.kind == .paymentFailed)
        let debit = document("Das Lastschriftmandat für Ihre Rechnung konnte nicht eingezogen werden.", subject: "Zahlung fehlgeschlagen")
        #expect(MailExtraction.evidence(for: debit, proposed: nil).first?.kind == .paymentFailed)
    }

    @Test func aPriceChangeMustConcernTheReadersOwnService() {
        let schedule = document("""
        Updated fee schedule
        From 1 May 2026 the Basic plan costs €6.00 per month and the Pro plan €12.00 per month.
        Read the updated terms on our website.
        """, subject: "Price update", sender: "Quillon Mobile <news@quillon.example>")
        #expect(MailExtraction.verify([event("Quillon Mobile", .priceChange, amount: "€12.00", cycle: .monthly)], in: schedule).first?.kind == .other)
        #expect(MailExtraction.evidence(for: schedule, proposed: nil).first?.kind == .other)
        let own = document("From 1 May 2026 your Pro plan will cost €12.00 per month instead of €10.00.", subject: "Price update",
                           sender: "Quillon Mobile <news@quillon.example>")
        let changed = MailExtraction.verify([event("Quillon Mobile", .priceChange, amount: "€12.00", cycle: .monthly)], in: own)
        #expect(changed.first?.kind == .priceChange && changed.first?.amount == 12)
        let italian = document("Dal 1° maggio 2026 il canone del tuo abbonamento passa da 7,99 € a 8,99 € al mese.", subject: "Aggiornamento del prezzo")
        #expect(MailExtraction.verify([event("Example Cloud", .priceChange, amount: "8,99 €")], in: italian).first?.kind == .priceChange)
        // A registrar's general .tld notice is not about the reader's domain; one naming it is.
        let tld = document("The renewal price of .io domains is changing to $49.00 per year from 1 May 2026.", subject: "Price change for .io",
                           sender: "Kestrel Domains <news@kestreldomains.example>")
        #expect(MailExtraction.verify([event("Kestrel Domains", .priceChange, amount: "$49.00")], in: tld).first?.kind == .other)
        let mine = document("kestrel-garden.io will renew on 4 July 2026 at the new price of $49.00 per year.", subject: "Price change for .io",
                            sender: "Kestrel Domains <news@kestreldomains.example>")
        #expect(MailExtraction.verify([event("Kestrel Domains", .priceChange, amount: "$49.00")], in: mine).first?.kind == .priceChange)
    }

    @Test func theReadersOwnNameIsNeverTheMerchant() {
        let invoice = MailExtraction.Document(BillingMessage(
            subject: "Fattura n. 2026/118", sender: "fatture@example-studio.example",
            body: "Gentile Mario Bianchi,\nIntestatario: Mario Bianchi\nCanone mensile hosting: 12,20 €\nTotale pagato: 12,20 €",
            source: "To: Mario Bianchi <mario.bianchi@example.com>\nSubject: Fattura\n\nbody"), date: messageDate, messageID: "m1")
        #expect(MailExtraction.readerNames(in: invoice).contains("Mario Bianchi"))
        let found = MailExtraction.verify([event("Mario Bianchi", .charge, amount: "12,20 €")], in: invoice)
        #expect(found.first?.merchant.name != "Mario Bianchi" && found.first?.amount == Decimal(string: "12.20"))
        let greeting = document("Hi Sam,\nThanks for your payment of $15.00 to Harbor Lane Studio.\nPaid by: Sam Carter", subject: "Receipt",
                                sender: "Stripe <receipts@stripe.com>")
        let paid = MailExtraction.verify([event("Sam Carter", .charge, amount: "$15.00")], in: greeting)
        #expect(paid.first?.merchant.name != "Sam Carter" && paid.first?.merchant.name.contains("Sam") == false)
        let german = document("Kunde: Anna Vogel\nRechnung für Ihr Abo bei Lindgrün Kaffee\nGesamtbetrag 24,00 €", subject: "Rechnung",
                              sender: "Lindgrün Kaffee <rechnung@lindgruen.example>")
        #expect(MailExtraction.verify([event("Anna Vogel", .charge, amount: "24,00 €")], in: german).first?.merchant.name == "Lindgrün Kaffee")
        // A business whose name shares a word with the reader stays the merchant.
        let shared = document("Hi Sam,\nYour receipt from Sam's Bakery\nTotal paid $9.00", subject: "Receipt", sender: "Stripe <receipts@stripe.com>")
        #expect(MailExtraction.verify([event("Sam's Bakery", .charge, amount: "$9.00")], in: shared).first?.merchant.name.contains("Bakery") == true)
        // A greeting to a role is not a name.
        #expect(MailExtraction.readerNames(in: document("Dear Example Cloud customer,\nTotal paid €9.99")).isEmpty)
    }

    @Test func aLineItemWithACountGivesWayToTheTotal() {
        let flight = document("Buchungscode: VL4K9P\nTarif 2 × 196,30 €\nGesamtpreis 412,60 €\nBezahlt mit Kreditkarte", subject: "Buchungsbestätigung")
        let found = MailExtraction.verify([event("Example Cloud", .charge, amount: "2 × 196,30 €")], in: flight)
        #expect(found.first?.kind == .charge && found.first?.amount == Decimal(string: "412.60"))
    }

    // MARK: Round 5: the gate before the model

    /// Every fixture the gate settles without the model must read exactly as labelled; the rest go to the model.
    @Test(arguments: ["tuning", "held-out", "held-out-2", "held-out-3", "held-out-4", "held-out-5", "held-out-6", "held-out-7", "held-out-8", "held-out-9", "long"])
    func theGateSettlesOnlyWhatItReadsCorrectly(set: String) {
        let fixtures = ExtractionFixtures.set(named: set)
        var skipped = [String]()
        for fixture in fixtures {
            let message = BillingMessage(subject: fixture.subject, sender: fixture.sender, body: fixture.body, source: "")
            let document = MailExtraction.Document(message, date: ExtractionFixture.messageDate, messageID: fixture.name)
            let found: [MailEvidence]
            switch MailExtraction.gate(document) {
            case .model: continue
            case .other(let evidence), .receipt(let evidence): found = evidence
            }
            skipped.append(fixture.name)
            for expected in fixture.expected {
                let accepted = [expected.kind] + expected.alsoKinds
                let pick = found.first
                #expect(pick.map { accepted.contains($0.kind) } == true, "\(set)/\(fixture.name): kind \(pick?.kind.rawValue ?? "nil")")
                guard expected.kind != .other else { continue }
                let produced = MailExtraction.compact(pick?.merchant.name ?? "")
                #expect(expected.merchants.contains { name in
                    let wanted = MailExtraction.compact(name)
                    return produced == wanted || (produced.count >= 3 && (produced.contains(wanted) || wanted.contains(produced)))
                }, "\(set)/\(fixture.name): merchant \(pick?.merchant.name ?? "nil")")
                if let amount = expected.amount {
                    #expect(pick?.amount == amount && pick?.currency == expected.currency, "\(set)/\(fixture.name): amount")
                }
                if expected.scoresCycle { #expect(pick?.statedCycle == expected.cycle, "\(set)/\(fixture.name): cycle") }
            }
        }
        print("GATE [\(set)] \(skipped.count)/\(fixtures.count) without the model: \(skipped.joined(separator: ", "))")
    }

    @Test func theGateKeepsSubscriptionWordingForTheModel() {
        let receipt = document("Thank you for your order.\nTotal paid: €24.00", subject: "Your receipt", sender: "Harbor Lane <shop@harborlane.example>")
        guard case .receipt(let found) = MailExtraction.gate(receipt) else { Issue.record("not settled"); return }
        #expect(found.first?.kind == .charge && found.first?.amount == 24 && found.first?.merchant.name == "Harbor Lane")
        let shipped = document("Your parcel is on its way.", subject: "Shipped", sender: "Harbor Lane <shop@harborlane.example>")
        guard case .other = MailExtraction.gate(shipped) else { Issue.record("not other"); return }
        for body in ["Your plan renews on 4 April 2026.\nTotal paid: €24.00", "Total paid: €24.00 per month",
                     "Thank you for your order.\nTotal paid: €24.00\nYour subscription is active.",
                     "Il pagamento non è riuscito.", "Bienvenue ! Total payé : 24,00 €"] {
            guard case .model = MailExtraction.gate(document(body, subject: "Receipt")) else { Issue.record("\(body)"); continue }
        }
        // A receipt the deterministic reading cannot settle (no labelled total) still goes to the model.
        guard case .model = MailExtraction.gate(document("Coffee beans €12.00\nMug €8.00", subject: "Your receipt")) else {
            Issue.record("unsettled receipt skipped the model"); return
        }
    }

    @Test func eachMessageIsCountedByHowItWasHandled() async throws {
        let before = MailExtraction.stats.routes
        let shipped = document("Your parcel is on its way.", subject: "Shipped", sender: "Harbor Lane <shop@harborlane.example>")
        #expect(try await MailExtraction.extract(shipped).route == .noModelOther)
        let receipt = document("Thank you for your order.\nTotal paid: €24.00", subject: "Your receipt", sender: "Harbor Lane <shop@harborlane.example>")
        let read = try await MailExtraction.extract(receipt)
        #expect(read.route == .noModelReceipt && read.evidence.first?.amount == 24)
        _ = try await MailExtraction.evidence(in: BillingMessage(subject: "Receipt", sender: "PayPal <service@paypal.com>",
                                                                 body: "You sent a payment of $5.00 USD to Example Media.", source: ""),
                                              date: messageDate, messageID: "p9")
        let after = MailExtraction.stats.routes
        for route in [MailExtraction.Route.noModelOther, .noModelReceipt, .parser] {
            #expect(after[route, default: 0] >= before[route, default: 0] + 1, "\(route)")
        }
    }

    // MARK: Round 6: shapes from the second live scan

    @Test func aDirectSenderIsTheMerchantAndBodyNamesAreAtMostTheProduct() {
        let hosting = document("Il dominio orto-blu.it è stato rinnovato presso il registro .it per 12 mesi.\nTotale pagato: 14,90 €",
                               subject: "Rinnovo dominio completato", sender: "Hostora <fatture@hostora.example>")
        #expect(MailExtraction.verify([event("Registro .it", .charge, amount: "14,90 €")], in: hosting).first?.merchant.name == "Hostora")
        let insurer = document("Rinnovo acquistato con successo.\nPolizza auto AB123CD\nTotale: 459,74 €", subject: "Rinnovo acquistato con successo",
                               sender: "Assicura Uno <noreply@assicurauno.example>")
        for proposal in ["Car renewal AB123CD", "Repair Carrozzeria Lume"] {
            let found = MailExtraction.verify([event(proposal, .charge, amount: "459,74 €")], in: insurer)
            #expect(found.first?.merchant.name == "Assicura Uno", "\(proposal)")
        }
        let fees = document("Avviso di pagamento della seconda rata delle tasse universitarie: 820,00 €.\nLa cerimonia si terrà al Teatro Vespri.",
                            subject: "Tasse universitarie: seconda rata", sender: "Segreteria Ateneo Nord <segreteria@ateneonord.example>")
        let university = MailExtraction.verify([event("Teatro Vespri", .upcomingCharge, amount: "820,00 €")], in: fees).first
        #expect(university?.merchant.name != "Teatro Vespri" && MailExtraction.compact(university?.merchant.name ?? "").contains("ateneonord"))
        // A carrier display name keeps the business it carries; a free-mail sender keeps the model's merchant.
        let carried = document("Thanks for your booking. Total paid: €30.00", subject: "Receipt", sender: "Studio Arco via Bookly <noreply@bookly.example>")
        #expect(MailExtraction.verify([event("Studio Arco", .charge, amount: "€30.00")], in: carried).first?.merchant.name == "Studio Arco")
        let person = document("Ciao, ecco la ricevuta delle lezioni di chitarra della Scuola Nota. Totale pagato: 60,00 €", subject: "Ricevuta",
                              sender: "Luca Verdi <luca.verdi@gmail.com>")
        #expect(MailExtraction.verify([event("Scuola Nota", .charge, amount: "60,00 €")], in: person).first?.merchant.name == "Scuola Nota")
    }

    @Test func anInvoiceNoticeWithItsDueDateReadsTheSameEveryMonth() {
        for (subject, body) in [("Fattura Linea Aurora linea Fissa - Ottobre - scadenza 15/11/2026", "In allegato la fattura mensile della tua linea fissa."),
                                ("Fattura Linea Aurora linea Fissa - Novembre - scadenza 15/12/2026", "In allegato la fattura mensile della tua linea fissa.")] {
            let doc = document(body, subject: subject, sender: "Linea Aurora <fatture@lineaaurora.example>")
            guard case .receipt(let found) = MailExtraction.gate(doc) else { Issue.record("\(subject) went to the model"); continue }
            #expect(found.first?.kind == .upcomingCharge && found.first?.amount == nil && found.first?.statedCycle == .monthly)
            #expect(found.first?.nextChargeDate == day(subject.contains("Ottobre") ? "2026-11-15" : "2026-12-15"))
        }
        let english = document("Your invoice is attached.", subject: "Your invoice is ready — due 15 Nov 2026", sender: "Quillon <billing@quillon.example>")
        guard case .receipt(let en) = MailExtraction.gate(english) else { Issue.record("english"); return }
        #expect(en.first?.kind == .upcomingCharge && en.first?.nextChargeDate == day("2026-11-15"))
        let german = document("Ihre Rechnung finden Sie im Anhang.", subject: "Ihre Rechnung für Oktober – fällig am 15.11.2026",
                              sender: "Wohnwerk <rechnung@wohnwerk.example>")
        guard case .receipt(let de) = MailExtraction.gate(german) else { Issue.record("german"); return }
        #expect(de.first?.nextChargeDate == day("2026-11-15"))
    }

    @Test func otherCarriesNothing() {
        let lawyer = document("Gentile cliente, le invio la bozza del contratto di locazione. Il canone mensile proposto è di 850,00 €.",
                              subject: "Bozza contratto", sender: "Studio Legale Riva <avv.riva@studioriva.example>")
        for proposal in [event("Studio Legale Riva", .other, amount: "850,00 €", product: "Contratto di locazione", cycle: .monthly, next: "1 aprile 2026"),
                         event("Studio Legale Riva", .charge, amount: "€ 120,00", cycle: .monthly)] {
            let found = MailExtraction.verify([proposal], in: lawyer).first
            if found?.kind == .other {
                #expect(found?.amount == nil && found?.statedCycle == nil && found?.nextChargeDate == nil && found?.product == nil)
            }
        }
    }

    @Test func moneyPaidToTheReaderIsNotACharge() {
        let letter = document("""
        Gentile Marco,
        con la presente ti proponiamo la risoluzione consensuale del rapporto di lavoro.
        A titolo di incentivo all'esodo ti sarà corrisposta una somma lorda pari a 78.000,02 €.
        """, subject: "Proposta di risoluzione consensuale incentivata", sender: "Risorse Umane Delta <hr@deltaspa.example>")
        guard case .other = MailExtraction.gate(letter) else { Issue.record("not settled as other"); return }
        #expect(MailExtraction.verify([event("Delta", .charge, amount: "78.000,02 €")], in: letter).first?.kind == .other)
        for (subject, body) in [("Your payout is on its way", "We've sent you a payout of €42.10 for your sales."),
                                ("Cashback accreditato", "Il tuo cashback di 12,40 € è stato accreditato."),
                                ("Ihre Gehaltsabrechnung März", "Ihre Gehaltsabrechnung für März steht bereit. Auszahlung: 2.410,00 €")] {
            let doc = document(body, subject: subject, sender: "Paylane <noreply@paylane.example>")
            #expect(MailExtraction.verify([event("Paylane", .charge, amount: "1")], in: doc).allSatisfy { $0.kind == .other }, "\(subject)")
        }
    }

    @Test func aGuideOrADigestIsNotAnEvent() {
        let guide = document("""
        Come disdire un contratto di hosting in tre passi.
        1. Controlla la scadenza del contratto.
        2. Invia la disdetta con preavviso.
        Annulla l'iscrizione alla newsletter
        """, subject: "Guida: come disdire un contratto di hosting", sender: "Hostora <news@hostora.example>")
        guard case .other = MailExtraction.gate(guide) else { Issue.record("guide went to the model"); return }
        #expect(MailExtraction.verify([event("Hostora", .cancelled)], in: guide).first?.kind == .other)
        let headlines = (1...10).map { "Titolo \($0): rincari sugli abbonamenti e il nuovo mandato del governo, l'analisi" }
        let digest = document((headlines + ["Disiscriviti da questa newsletter"]).joined(separator: "\n"),
                              subject: "La rassegna del mattino", sender: "Il Quotidiano <rassegna@quotidiano.example>")
        guard case .other = MailExtraction.gate(digest) else { Issue.record("digest went to the model"); return }
        for kind in [MailEvidence.Kind.authorization, .cancelled, .started] {
            #expect(MailExtraction.verify([event("Il Quotidiano", kind)], in: digest).first?.kind == .other)
        }
        // The reader's own cancellation stays one.
        let own = document("Hai disdetto il tuo contratto di hosting. Il servizio resta attivo fino al 31 marzo 2026.",
                           subject: "Disdetta confermata", sender: "Hostora <supporto@hostora.example>")
        #expect(MailExtraction.verify([event("Hostora", .cancelled, ends: "31 marzo 2026")], in: own).first?.kind == .cancelled)
    }

    @Test func aReadySubscriptionIsAStart() {
        let ready = document("Hi Nora, you can start using Lumio Plus right away.", subject: "Your Lumio Subscription is ready",
                             sender: "Lumio <hello@lumio.example>")
        #expect(MailExtraction.verify([event("Lumio", .other)], in: ready).first?.kind == .started)
        #expect(MailExtraction.evidence(for: ready, proposed: nil).first?.kind == .started)
        let invented = MailExtraction.verify([event("Lumio", .started, amount: "$19.99", cycle: .monthly)], in: ready).first
        #expect(invented?.kind == .started && invented?.amount == nil)
        let italian = document("Da oggi puoi usare tutte le funzioni.", subject: "Il tuo abbonamento è attivo", sender: "Lumio <ciao@lumio.example>")
        #expect(MailExtraction.verify([event("Lumio", .other)], in: italian).first?.kind == .started)
        let signUp = document("""
        You've successfully subscribed to Lumio Plus. Your subscription will automatically renew monthly.
        Lumio Plus Subscription $20.00
        Tax: $4.40
        Total: $24.40
        """, subject: "Thanks for subscribing", sender: "Lumio <billing@lumio.example>")
        for amount in ["$20.00", "$24.40"] {
            let found = MailExtraction.verify([event("Lumio", .charge, amount: amount)], in: signUp).first
            #expect(found?.kind == .started && found?.amount == Decimal(string: "24.40") && found?.currency == "USD" && found?.statedCycle == .monthly, "\(amount)")
        }
    }

    @Test func aGymWelcomeIsTheRecurringPriceAndAPlainPaymentKeepsItsAmount() {
        let welcome = document("Bienvenue chez Forma Club !\nVotre abonnement : 9,99 € les 4 premières semaines, puis 24,99 € toutes les 4 semaines.",
                               subject: "Bienvenue chez Forma Club", sender: "Forma Club <bonjour@formaclub.example>")
        for amount in ["9,99 €", "24,99 €"] {
            let found = MailExtraction.verify([event("Forma Club", .started, amount: amount, intro: amount == "9,99 €")], in: welcome).first
            #expect(found?.kind == .started && found?.amount == Decimal(string: "24.99") && found?.statedCycle == .everyFourWeeks, "\(amount)")
        }
        let card = document("Votre paiement a bien été effectué.\nCarte de remplacement 20,00", subject: "Confirmation de paiement",
                            sender: "Forma Club <bonjour@formaclub.example>")
        let paid = MailExtraction.verify([event("Forma Club", .charge, amount: "20,00")], in: card).first
        #expect(paid?.kind == .charge && paid?.amount == 20)
    }

    @Test func aYearlyPolicyIsNeverItsInstalment() {
        let policy = document("""
        Rinnovo acquistato con successo.
        Polizza auto AB123CD, durata della copertura: 12 mesi.
        Totale pagato: 459,74 €
        Puoi anche pagare in comode rate: oppure 12 rate da 38,31 €/mese.
        """, subject: "Rinnovo acquistato con successo", sender: "Assicura Uno <noreply@assicurauno.example>")
        for proposal in [event("Assicura Uno", .charge, amount: "459,74 €", cycle: .monthly), event("Assicura Uno", .charge, amount: "38,31 €", cycle: .monthly)] {
            let found = MailExtraction.verify([proposal], in: policy).first
            #expect(found?.amount == Decimal(string: "459.74") && found?.statedCycle == .yearly, "\(proposal.amount ?? "")")
        }
    }

    @Test func aCancellationKeepsItsEndDateAndNoStrayFigure() {
        let cancelled = document("You've cancelled your Basic 100 GB plan. You keep access until 19 Jul 2026.\nRemaining value: 4,12",
                                 subject: "Your plan has been cancelled", sender: "Cloudbox <billing@cloudbox.example>")
        for amount in ["4,12", "100"] {
            let found = MailExtraction.verify([event("Cloudbox", .cancelled, amount: amount, ends: "19 Jul 2026")], in: cancelled).first
            #expect(found?.kind == .cancelled && found?.amount == nil && found?.accessEnds == day("2026-07-19"), "\(amount)")
        }
        let priced = document("You've cancelled your Basic plan (€2.99/month). You keep access until 19 Jul 2026.", subject: "Plan cancelled",
                              sender: "Cloudbox <billing@cloudbox.example>")
        #expect(MailExtraction.verify([event("Cloudbox", .cancelled, amount: "€2.99", ends: "19 Jul 2026")], in: priced).first?.amount == Decimal(string: "2.99"))
    }

    @Test func nextChargeDatesInGermanAndInATrial() {
        let bill = document("Ihre Mobilfunkrechnung für März.\nDer Betrag von 24,99 € wird am 15.12.2026 abgebucht.", subject: "Ihre Rechnung",
                            sender: "Funkwerk <rechnung@funkwerk.example>")
        #expect(MailExtraction.verify([event("Funkwerk", .upcomingCharge, amount: "24,99 €")], in: bill).first?.nextChargeDate == day("2026-12-15"))
        let trial = document("Your free trial has started. After it ends, your plan begins at $9.99/month starting December 9, 2026.",
                             subject: "Welcome to Lumio", sender: "Lumio <hello@lumio.example>")
        #expect(MailExtraction.verify([event("Lumio", .started, amount: "$9.99")], in: trial).first?.nextChargeDate == day("2026-12-09"))
    }

    // MARK: Round 7: direction of money, editorial prices, sign-ups, completed renewals

    @Test(arguments: [
        ("Votre virement de 86,40 € est en route", "Bonjour Claire,\nnous vous avons versé 86,40 € pour vos ventes de novembre. Le virement arrivera sur votre compte sous 2 jours.", "Grenier Malin <ventes@greniermalin.example>", "86,40 €"),
        ("Pagamento delle tue vendite", "Ciao Andrea, ti abbiamo accreditato 54,20 € per le vendite di febbraio sul tuo conto.", "Usatissimo <pagamenti@usatissimo.example>", "54,20 €"),
        ("Auszahlung Ihrer Verkäufe", "Hallo Jonas, wir haben Ihnen 112,00 € für Ihre Verkäufe im Februar überwiesen.", "Kramkiste <service@kramkiste.example>", "112,00 €"),
        ("Your transfer of $64.00 is on its way", "Hi Mia, your transfer of $64.00 is on its way to your bank account and should arrive within 2 business days.", "Crafthaven <payments@crafthaven.example>", "$64.00"),
        ("Te hemos pagado tus ventas", "Hola Pablo, te hemos transferido 33,75 € por tus ventas de febrero.", "Rastro Uno <pagos@rastrouno.example>", "33,75 €"),
        ("Uitbetaling onderweg", "Hoi Sanne, we hebben € 48,10 aan je uitbetaald voor je verkopen.", "Tweedekans <betalingen@tweedekans.example>", "€ 48,10")
    ])
    func moneyMovingToTheReaderIsNeverACharge(subject: String, body: String, sender: String, amount: String) {
        let doc = document(body, subject: subject, sender: sender)
        #expect(MailExtraction.paysTheReader(doc), "\(subject)")
        if case .model = MailExtraction.gate(doc) { Issue.record("\(subject) went to the model") }
        #expect(MailExtraction.verify([event("x", .charge, amount: amount)], in: doc).allSatisfy { $0.kind == .other }, "\(subject)")
        // The reader's own payment going out stays a charge.
        let paid = document("Ti abbiamo addebitato 9,99 € per il tuo abbonamento mensile.\nTotale addebitato: 9,99 €", subject: "Pagamento ricevuto",
                            sender: "Lettura Viva <abbonamenti@letturaviva.example>")
        #expect(!MailExtraction.paysTheReader(paid))
    }

    @Test func aPriceInsideHeadlinesIsNotABill() {
        let italian = document("""
        Buongiorno Marco, ecco le notizie di oggi.
        1. Il governo e il nuovo mandato: cosa cambia da aprile
        2. Bollette, a marzo la luce scende del 3 per cento
        3. Streaming, gli abbonamenti aumentano ancora: 13,99 € al mese per il piano standard
        4. Meteo: torna il sole nel fine settimana
        Disiscriviti | Gestisci le preferenze
        """, subject: "La Gazzetta Lume di martedì: mandato, bollette e abbonamenti", sender: "La Gazzetta Lume <notizie@gazzettalume.example>")
        let english = document("""
        Good morning, here is what matters today.
        1. Streaming plans rise again: the standard plan now costs $17.99 a month
        2. Mortgage rates hold steady for a third week
        3. A new bill would cap overdraft fees at $5
        4. The weekend forecast: rain, then sun
        Unsubscribe | Manage preferences
        """, subject: "Tuesday briefing: streaming, mortgages and fees", sender: "The Daily Lantern <briefing@dailylantern.example>")
        for (doc, amount) in [(italian, "13,99 €"), (english, "$17.99")] {
            #expect(!MailExtraction.hasBillingGround(doc), "\(doc.subject)")
            for kind in [MailEvidence.Kind.charge, .upcomingCharge, .priceChange, .paymentFailed] {
                let found = MailExtraction.evidence(for: doc, proposed: [event(doc.sender.components(separatedBy: " <")[0], kind, amount: amount, cycle: .monthly)]).first
                #expect(found?.kind == .other && found?.amount == nil, "\(doc.subject) \(kind)")
            }
        }
    }

    /// The structural rule may not cost any true bill: every fixture labelled with a billing kind has receipt structure
    /// or a statement about the reader's own contract.
    @Test(arguments: ["tuning", "held-out", "held-out-2", "held-out-3", "held-out-4", "held-out-5", "held-out-6", "held-out-7", "held-out-8", "held-out-9", "long"])
    func everyLabelledBillHasItsGround(set: String) {
        for fixture in ExtractionFixtures.set(named: set) where fixture.expected.contains(where: {
            [.charge, .upcomingCharge, .priceChange, .paymentFailed].contains($0.kind) }) {
            let message = BillingMessage(subject: fixture.subject, sender: fixture.sender, body: fixture.body, source: "")
            let document = MailExtraction.Document(message, date: ExtractionFixture.messageDate, messageID: fixture.name)
            #expect(MailExtraction.hasBillingGround(document), "\(set)/\(fixture.name)")
        }
    }

    @Test(arguments: [
        ("Sonora - Tu nuevo plan", "Te has suscrito correctamente a Sonora Familiar. Tu suscripción se renovará automáticamente cada mes.\nSonora Familiar 14,99 €\nIVA 3,15 €\nTotal: 18,14 €\nMétodo de pago: Visa-1182", "Sonora <facturacion@sonora.example>", "18,14 €"),
        ("Lesezeit – Ihr neuer Tarif", "Sie haben Lesezeit Plus erfolgreich abonniert. Ihr Abo verlängert sich monatlich.\nLesezeit Plus 8,40 €\nMwSt. 1,59 €\nGesamt: 9,99 €", "Lesezeit <abo@lesezeit.example>", "9,99 €"),
        ("Je nieuwe abonnement", "Je bent geabonneerd op Fietsroute Pro. Je abonnement wordt elke maand verlengd.\nFietsroute Pro € 4,95\nBTW € 1,04\nTotaal: € 5,99", "Fietsroute <hallo@fietsroute.example>", "€ 5,99"),
        ("O seu novo plano", "Você assinou o Receitas Já Premium. A sua assinatura está ativa e renova todos os meses.\nReceitas Já Premium 6,50 €\nIVA 1,49 €\nTotal: 7,99 €", "Receitas Já <ola@receitasja.example>", "7,99 €"),
        ("Il tuo nuovo piano", "Ti sei abbonato a Cinelibro Plus. Il tuo abbonamento si rinnova ogni mese.\nCinelibro Plus 8,19 €\nIVA 1,80 €\nTotale: 9,99 €", "Cinelibro <ciao@cinelibro.example>", "9,99 €"),
        ("Votre nouvelle formule", "Vous êtes abonné à Mots Croisés Club. Votre abonnement est activé et se renouvelle chaque mois.\nMots Croisés Club 3,33 €\nTVA 0,66 €\nTotal : 3,99 €", "Mots Croisés Club <bonjour@motscroises.example>", "3,99 €"),
        ("Je nieuwe puzzelabonnement", "Je bent geabonneerd op Puzzelkrant Wekelijks. Je abonnement wordt elke maand verlengd.\nPuzzelkrant Wekelijks € 4,12\nBTW € 0,87\nTotaal: € 4,99", "Puzzelkrant <hallo@puzzelkrant.example>", "€ 4,99"),
        ("Your new plan", "You're now subscribed to Tidepool Family. Your subscription renews monthly.\nTidepool Family $16.99\nTax $1.40\nTotal: $18.39", "Tidepool <billing@tidepool.example>", "$18.39")
    ])
    func aSignUpShowingItsFirstPaymentIsAStart(subject: String, body: String, sender: String, total: String) {
        let doc = document(body, subject: subject, sender: sender)
        #expect(MailExtraction.announcesReadySubscription(subject + "\n" + body), "\(subject)")
        let wanted = rangedTotal(total)
        for kind in [MailEvidence.Kind.upcomingCharge, .charge] {
            let found = MailExtraction.verify([event("x", kind, amount: total, cycle: .monthly)], in: doc).first
            #expect(found?.kind == .started && found?.amount == wanted && found?.statedCycle == .monthly, "\(subject) \(kind)")
        }
    }

    private func rangedTotal(_ text: String) -> Decimal? {
        Decimal(string: text.filter { $0.isNumber || $0 == "," || $0 == "." }.replacingOccurrences(of: ",", with: "."))
    }

    @Test(arguments: [
        ("Rinnovo dominio completato", "Ciao Paola, il rinnovo del dominio orto-lilla.example è stato completato.\nRinnovo dominio .example 1 anno 12,90 €\nIVA 22% 2,84 €\nTotale addebitato 15,74 €\nProssima scadenza: 04/11/2027", "Nidoweb <fatture@nidoweb.example>", "15,74 €", "2027-11-04"),
        ("Your domain renewal was successful", "Hi Sam, your renewal of fernhill.example was successful.\nDomain renewal, 1 year $15.00\nTax $3.20\nAmount charged $18.20\nNext renewal: 4 Nov 2027", "Hostlark <billing@hostlark.example>", "$18.20", "2027-11-04"),
        ("Renouvellement effectué", "Bonjour, le renouvellement de votre nom de domaine jardin-bleu.example a bien été effectué.\nRenouvellement 1 an 10,75 €\nTVA 2,15 €\nMontant débité : 12,90 €\nProchaine échéance : 04/11/2027", "Toilenet <factures@toilenet.example>", "12,90 €", "2027-11-04")
    ])
    func aCompletedRenewalIsAChargeWithItsNextDate(subject: String, body: String, sender: String, total: String, next: String) {
        let doc = document(body, subject: subject, sender: sender)
        for proposal in [event("x", .upcomingCharge, amount: total, cycle: .yearly, next: "04/11/2027"), event("x", .upcomingCharge, amount: total, cycle: .yearly)] {
            let found = MailExtraction.verify([proposal], in: doc).first
            #expect(found?.kind == .charge && found?.amount == rangedTotal(total) && found?.statedCycle == .yearly, "\(subject)")
            #expect(found?.nextChargeDate == day(next), "\(subject)")
        }
        // A bill still to pay stays upcoming.
        let due = document("La fattura di rinnovo del dominio è disponibile.\nTotale da pagare: 15,74 €\nScadenza pagamento: 20/03/2026",
                           subject: "Fattura rinnovo dominio", sender: "Nidoweb <fatture@nidoweb.example>")
        #expect(MailExtraction.verify([event("x", .upcomingCharge, amount: "15,74 €")], in: due).first?.kind == .upcomingCharge)
    }

    // MARK: Round 8: quotes, cross-sells, expiry reminders, footers, first periods, one-off purchases

    @Test func aRenewalQuoteIsUpcomingAtItsTotalNeverItsInstalment() {
        let italian = document("""
        Ciao Marco,
        la tua polizza Auto è in scadenza e il veicolo sarà coperto fino al giorno 29 giugno 2026: completa subito l'acquisto del preventivo.
        Prezzo totale: € 459,74 oppure € 45,97 mese
        [ACQUISTA ORA]
        Metodo di pagamento: Avevi pagato la tua polizza in scadenza con Carta di Credito
        """, subject: "Rinnova la polizza per il veicolo AB123CD", sender: "Assicura Uno <noreply@assicurauno.example>")
        let english = document("""
        Hi Sam,
        your car policy expires on 29 June 2026: complete your purchase now to stay covered.
        Total price: £512.30 or £51.23 a month
        [BUY NOW]
        Payment method: last time you paid with a credit card
        """, subject: "Renew the policy for vehicle KM21 XRT", sender: "Harbor Mutual <policies@harbormutual.example>")
        for (doc, total, monthly, currency) in [(italian, "459,74", "45,97", "€ "), (english, "512.30", "51.23", "£")] {
            for (amount, cycle) in [(currency + total, BillingCycle.yearly), (currency + monthly, .monthly)] {
                for kind in [MailEvidence.Kind.charge, .upcomingCharge] {
                    let found = MailExtraction.verify([event("x", kind, amount: amount, cycle: cycle)], in: doc).first
                    #expect(found?.kind == .upcomingCharge && found?.amount == Decimal(string: total.replacingOccurrences(of: ",", with: ".")),
                            "\(doc.subject) \(amount) \(kind)")
                    #expect(found?.statedCycle == .yearly && found?.nextChargeDate == day("2026-06-29"), "\(doc.subject) \(amount)")
                }
            }
        }
    }

    @Test func aRenewalConfirmationWhoseOnlyFigureIsACrossSellHasNoAmount() {
        let italian = document("""
        Ciao Marco, grazie per aver rinnovato la tua polizza con Assicura Uno!
        La tua polizza sarà attiva dal 29 giugno 2026.
        # Rinnovo auto AB123CD
        * Polizza n° PRP000000000
        * Decorrenza 29 giugno 2026
        Polizza Famiglia
        *Proteggi la tua famiglia da € 58*
        Preventivo in un minuto
        * Tariffa di € 58 in vigore da gennaio 2021
        """, subject: "Conferma di rinnovo della tua polizza", sender: "Assicura Uno <noreply@assicurauno.example>")
        let english = document("""
        Hi Sam, thanks for renewing your policy with Harbor Mutual!
        Your policy will be active from 29 June 2026.
        # Car renewal KM21 XRT
        * Policy no. HMP000000001
        * Start date 29 June 2026
        Home cover
        *Protect your home from £12*
        Get a quote in a minute
        * Rate of £12 valid since January 2021
        """, subject: "Your renewal is confirmed", sender: "Harbor Mutual <policies@harbormutual.example>")
        for (doc, names, amount, brand) in [(italian, ["Rinnovo auto AB123CD", "Proteggi la tua famiglia da"], "€ 58", "Assicura Uno"),
                                            (english, ["Car renewal KM21 XRT", "Protect your home from"], "£12", "Harbor Mutual")] {
            let found = MailExtraction.verify(names.map { event($0, .charge, amount: amount, cycle: .monthly) }, in: doc)
            #expect(found.count == 1, "\(doc.subject)")
            #expect(found.first?.kind == .charge && found.first?.amount == nil && found.first?.merchant.name == brand, "\(doc.subject)")
            #expect(found.first?.statedCycle == nil || found.first?.statedCycle == .yearly, "\(doc.subject)")
        }
        // A starting price is an offer; a range from one price to another is a price change.
        #expect(MailExtraction.isInvitation("Proteggi la tua casa da € 58"))
        #expect(MailExtraction.isInvitation("Plans from $5 a month"))
        #expect(!MailExtraction.isInvitation("Il prezzo passa da 9,99 € a 12,99 € al mese"))
        #expect(!MailExtraction.isInvitation("Vanaf 1 april 2026 betaal je € 132,00 per maand."))
    }

    @Test func anExpiryReminderIsTheUpcomingRenewalOnItsDate() {
        let italian = document("""
        Ciao Nora,
        ti scriviamo per ricordarti che il tuo abbonamento a Rivista Orsa scadrà fra due settimane.
        Puoi attivare il rinnovo automatico dalla tua area personale.
        Rinnova ora il tuo abbonamento
        """, subject: "Nora il tuo abbonamento scadrà fra 2 settimane", sender: "Rivista Orsa <abbonamenti@rivistaorsa.example>")
        let english = document("Hi Tom,\nyour Fernleaf subscription expires in 3 days.\nTurn on auto-renew in your account, or renew now.",
                               subject: "Your subscription expires in 3 days", sender: "Fernleaf <hello@fernleaf.example>")
        let german = document("Hallo Jana,\nIhr Abo von Lesekreis läuft in 14 Tagen ab.\nJetzt verlängern und weiterlesen.",
                              subject: "Ihr Abo läuft bald ab", sender: "Lesekreis <abo@lesekreis.example>")
        for (doc, next) in [(italian, "2026-03-18"), (english, "2026-03-07"), (german, "2026-03-18")] {
            for proposal in [event(brand(doc), .other), event(brand(doc), .upcomingCharge), event(brand(doc), .ended)] {
                let found = MailExtraction.verify([proposal], in: doc).first
                #expect(found?.kind == .upcomingCharge && found?.amount == nil && found?.nextChargeDate == day(next), "\(doc.subject) \(proposal.kind)")
            }
            let fallback = MailExtraction.evidence(for: doc, proposed: nil).first
            #expect(fallback?.kind == .upcomingCharge && fallback?.nextChargeDate == day(next), "\(doc.subject) fallback")
        }
        // A subscription the reader chose not to renew simply ends.
        let ending = document("Hai disattivato il rinnovo automatico: il tuo abbonamento a Rivista Orsa scadrà il 30 marzo 2026 e non verrà rinnovato.",
                              subject: "Il tuo abbonamento scadrà il 30 marzo", sender: "Rivista Orsa <abbonamenti@rivistaorsa.example>")
        let ended = MailExtraction.verify([event("Rivista Orsa", .cancelled, ends: "30 marzo 2026")], in: ending).first
        #expect(ended?.kind == .cancelled && ended?.accessEnds == day("2026-03-30"))
        // An expiry already past is not a renewal to come.
        let past = document("Il tuo abbonamento a Rivista Orsa è scaduto il 1 marzo 2026. Rinnova ora a 39,00 €.", subject: "Il tuo abbonamento è scaduto",
                            sender: "Rivista Orsa <abbonamenti@rivistaorsa.example>")
        #expect(MailExtraction.verify([event("Rivista Orsa", .ended)], in: past).first?.kind == .ended)
    }

    @Test func aFooterSayingWhyTheMailWasSentAddressesNoOne() {
        let italian = document("""
        Buongiorno, ecco il Mattino Lume di oggi.
        Il comune sospende il rinnovo dei permessi di sosta per i residenti
        Treni, da lunedì cambiano gli orari regionali
        Ricevi questa email perché hai attivato un abbonamento a Il Mattino Lume.
        Disiscriviti
        """, subject: "Il Mattino Lume di mercoledì", sender: "Il Mattino Lume <newsletter@mattinolume.example>")
        let english = document("""
        Good morning, here is today's Lantern.
        City council suspends the renewal of resident parking permits
        Rail timetables change from Monday
        You're receiving this email because you activated a subscription to The Lantern.
        Unsubscribe
        """, subject: "The Lantern, Wednesday edition", sender: "The Lantern <newsletter@lantern.example>")
        for doc in [italian, english] {
            #expect(!MailExtraction.addressesReader(doc), "\(doc.subject)")
            for kind in [MailEvidence.Kind.cancelled, .ended, .started] {
                #expect(MailExtraction.evidence(for: doc, proposed: [event("x", kind)]).first?.kind == .other, "\(doc.subject) \(kind)")
            }
        }
    }

    @Test func aFirstPeriodPriceIsIntroductoryAndConditionalPromoProseStatesNoCycle() {
        let french = document("""
        Bienvenue chez Salle Atlas !
        Si vous optez pour un abonnement annuel, vous aurez un sac de sport en cadeau.
        VOTRE ABONNEMENT
        Date: 29/08/2023 | Description: | Montant: | basic première période de 4 semaines: | 9.99€ | Paiement Unique: | Frais D'inscription: | 0 € |
        TOTAL: | 9.99 € | Total sans TVA: | 7.99 € | TVA 20%: | 2.00 €
        """, subject: "Bienvenue chez Salle Atlas", sender: "Salle Atlas <bonjour@salleatlas.example>")
        let english = document("""
        Welcome to Ironhall Gym!
        If you choose an annual membership, you'll get a free gym bag.
        YOUR MEMBERSHIP
        Date: 29/08/2023 | Description: | Amount: | basic first period of 4 weeks: | £9.99 | One-off: | Joining fee: | £0 |
        TOTAL: | £9.99 | Total excl. VAT: | £8.33 | VAT 20%: | £1.66
        """, subject: "Welcome to Ironhall Gym", sender: "Ironhall Gym <hello@ironhallgym.example>")
        for doc in [french, english] {
            for cycle in [BillingCycle.yearly, .everyFourWeeks] {
                let found = MailExtraction.verify([event("x", .started, amount: doc.subject.contains("Atlas") ? "9.99€" : "£9.99", cycle: cycle)], in: doc).first
                #expect(found?.kind == .started && found?.amount == Decimal(string: "9.99"), "\(doc.subject) \(cycle)")
                #expect(found?.isIntroductoryAmount == true && found?.statedCycle == .everyFourWeeks, "\(doc.subject) \(cycle)")
            }
        }
    }

    @Test func aTicketOrBookingNeverGetsACycle() {
        let flight = document("""
        Booking confirmed. Booking reference: QX7R2L
        Flight AB123 London – Lisbon, 12 April 2026
        Total paid: €188.63
        Join Skyclub: save 10% on every flight for a yearly fee of €49.
        """, subject: "Your booking confirmation", sender: "Velora Air <bookings@veloraair.example>")
        #expect(MailExtraction.verify([event("x", .charge, amount: "€188.63", cycle: .yearly)], in: flight).first?.statedCycle == nil)
        let coach = document("""
        Il tuo biglietto Roma – Napoli, 21 marzo 2026, ore 9:05
        Codice prenotazione: BX42K
        Prezzo biglietto 18,00 €
        Commissione di servizio 3,04 €
        Totale 21,04 €
        Il biglietto è valido 12 mesi per il cambio data.
        """, subject: "Il tuo biglietto", sender: "Corriera Blu <biglietti@corrierablu.example>")
        let fee = MailExtraction.verify([event("x", .charge, amount: "3,04 €", cycle: .yearly)], in: coach).first
        #expect(fee?.kind == .charge && fee?.statedCycle == nil)
        let festival = document("""
        Hallo Mia,
        deine Festival-Tickets für das Sonnwend Open Air sind reserviert.
        Bitte bezahle 89,00 € innerhalb einer Woche, sonst verfällt die Reservierung.
        Bestellnummer: SW-2026-4471
        """, subject: "Zahlungsfrist für deine Tickets", sender: "Sonnwend Open Air <tickets@sonnwend.example>")
        let deadline = MailExtraction.verify([event("x", .upcomingCharge, amount: "89,00 €", cycle: .weekly)], in: festival).first
        #expect(deadline?.kind == .upcomingCharge && deadline?.statedCycle == nil)
    }

    @Test func aPortuguesePayoutAndAFrenchDigestCarryNoCharge() {
        let payout = document("Olá Rita, transferimos 42,10 € para a sua conta bancária referentes às suas vendas de fevereiro.",
                              subject: "A sua transferência está a caminho", sender: "Feira Viva <pagamentos@feiraviva.example>")
        #expect(MailExtraction.paysTheReader(payout))
        #expect(MailExtraction.verify([event("x", .charge, amount: "42,10 €")], in: payout).allSatisfy { $0.kind == .other })
        let digest = document("""
        Bonjour, voici l'essentiel du jour.
        • Énergie : la facture moyenne grimpe à 1 450 € par an
        • Streaming : l'abonnement standard passe à 14,99 € par mois dès janvier
        • Rail : les nouveaux horaires de printemps
        Se désabonner
        """, subject: "L'essentiel du mardi", sender: "Le Phare Matin <lettre@pharematin.example>")
        #expect(!MailExtraction.hasBillingGround(digest))
        for kind in [MailEvidence.Kind.upcomingCharge, .charge, .priceChange] {
            let found = MailExtraction.evidence(for: digest, proposed: [event("Le Phare Matin", kind, amount: "14,99 €", cycle: .monthly)]).first
            #expect(found?.kind == .other && found?.amount == nil, "\(kind)")
        }
    }

    // MARK: Round 8, item 9: the model input carries each alternative once, however it is wrapped

    private static let paragraphs = [
        "Hi Nora, thanks for staying with Lumio. Your Lumio Plus subscription has renewed and your card has been charged for the coming month of streaming.",
        "Lumio Plus monthly plan, billed on the 4th of every month, includes offline downloads, four screens at once and the complete back catalogue.",
        "Amount charged: €12.99",
        "If you have questions about this charge, reply to this email or visit the help centre, where you can also change or cancel your plan at any time."
    ]

    /// A plain-text part as mailers write it: hard-wrapped at 76 columns, a blank line between paragraphs.
    private static func wrapped(_ paragraphs: [String], width: Int = 76) -> String {
        paragraphs.map { paragraph in
            var lines = [String](), current = ""
            for word in paragraph.split(separator: " ") {
                if !current.isEmpty, current.count + 1 + word.count > width { lines.append(current); current = "" }
                current += (current.isEmpty ? "" : " ") + word
            }
            return (lines + [current]).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// The previous line-key dedupe, kept here only to report what the input cost before.
    private static func lineKeyInput(_ parts: [String]) -> [String] {
        var kept = [String](), seen = Set<String>()
        for part in parts {
            let lines = MailExtraction.readableLines(part)
            guard !lines.isEmpty else { continue }
            let known = lines.filter { seen.contains(MailExtraction.compact($0)) }.count
            if !kept.isEmpty, Double(known) >= Double(lines.count) * 0.8 { continue }
            for line in lines {
                let key = MailExtraction.compact(line)
                if key.count >= 12, !seen.insert(key).inserted { continue }
                seen.insert(key)
                kept.append(line)
            }
        }
        return kept
    }

    private func input(body: String, sections: [String]) -> MailExtraction.Document {
        MailExtraction.Document(BillingMessage(subject: "Your Lumio receipt", sender: "Lumio <billing@lumio.example>", body: body, source: "",
                                               receiptSections: sections), date: messageDate, messageID: "w1")
    }

    @Test func aRewrappedTwinAddsNothingToTheInput() {
        let plain = Self.wrapped(Self.paragraphs)
        let rendered = "\n \n" + Self.paragraphs.joined(separator: "\n \n\n") + "\n \n"
        let plainLines = MailExtraction.readableLines(plain)
        for body in [plain, plain + "\n" + rendered] {
            let doc = input(body: body, sections: [plain, rendered])
            #expect(doc.lines == plainLines, "\(body.count)")
            #expect(doc.sections == [plain, rendered])
            let before = Self.lineKeyInput([body, plain, rendered]).joined(separator: "\n").count
            print("INPUT (a) body \(body.count) characters: before \(before), after \(doc.text.count)")
        }
    }

    @Test func aTwinWithOneNewLineAddsExactlyThatLine() {
        let plain = Self.wrapped(Self.paragraphs)
        let rendered = (Self.paragraphs + ["Next billing date: 4 January 2027"]).joined(separator: "\n \n")
        let doc = input(body: plain, sections: [plain, rendered])
        #expect(doc.lines == MailExtraction.readableLines(plain) + ["Next billing date: 4 January 2027"])
        // A new amount in a table keeps its label next to it.
        let table = Self.paragraphs.joined(separator: "\n") + "\nTotal :\n€14.99\n"
        let priced = input(body: plain, sections: [plain, table])
        #expect(priced.lines.suffix(2) == ["Total :", "€14.99"])
        // Words that appear only scattered across the kept text are not a known line.
        let scattered = Self.paragraphs.joined(separator: "\n") + "\nYour plan can be cancelled from the help centre at any time"
        let kept = input(body: plain, sections: [plain, scattered])
        #expect(kept.lines.last == "Your plan can be cancelled from the help centre at any time")
    }

    @Test func thePlayReceiptAsTheReaderJoinsItIsNotDoubledInTheInput() {
        let plain = PlayReceiptTests.readerPlain, rendered = PlayReceiptTests.readerRendered
        let plainLines = MailExtraction.readableLines(plain)
        for body in [plain + "\n" + rendered, plain] {
            let doc = MailExtraction.Document(BillingMessage(subject: "Your Google Play Order Receipt from 19 Jul 2026",
                                                             sender: "Google Play <googleplay-noreply@google.com>", body: body, source: "",
                                                             receiptSections: [plain, rendered]), date: messageDate, messageID: "w2")
            let keys = doc.lines.map(MailExtraction.compact).filter { $0.count >= 4 }
            #expect(keys.count == Set(keys).count, "repeated lines: \(keys.count - Set(keys).count)")
            #expect(doc.lines.count <= plainLines.count, "\(doc.lines.count) > \(plainLines.count)")
            #expect(doc.sections == [plain, rendered])
            let before = Self.lineKeyInput([body, plain, rendered]).joined(separator: "\n").count
            print("INPUT (c) body \(body.count) characters: before \(before), after \(doc.text.count)")
        }
    }

    @Test func round8FollowUpsFromTheHeldOutSet() {
        // A subject naming an expiry ahead is not a past expiry.
        let soon = document("Hola Ana,\ntu suscripción a Huerto Fácil caduca en 5 días.\nRenueva ahora desde tu cuenta.",
                            subject: "Tu suscripción caduca en 5 días", sender: "Huerto Fácil <hola@huertofacil.example>")
        let due = MailExtraction.verify([event("Huerto Fácil", .ended)], in: soon).first
        #expect(due?.kind == .upcomingCharge && due?.nextChargeDate == day("2026-03-09"))
        // The renewal price on its "renew now" line is what comes due.
        let priced = document("Il tuo abbonamento a Rivista Orsa scadrà il 30 marzo 2026.\nRinnova ora e non perdere nessun numero: un anno a 49,00 €.",
                              subject: "Il tuo abbonamento sta per scadere", sender: "Rivista Orsa <abbonamenti@rivistaorsa.example>")
        let renewal = MailExtraction.verify([event("Rivista Orsa", .upcomingCharge, amount: "49,00 €")], in: priced).first
        #expect(renewal?.amount == 49 && renewal?.statedCycle == .yearly && renewal?.nextChargeDate == day("2026-03-30"))
        // A German thank-you for renewing settles it even with a long clause in between.
        let thanks = document("Danke, dass Sie Ihre Hausratversicherung bei Sicherwerk für ein weiteres Jahr verlängert haben!\nPolicennummer SW000999111\nSchützen Sie Ihr Auto ab 9 € im Monat",
                              subject: "Ihre Verlängerung", sender: "Sicherwerk <service@sicherwerk.example>")
        let settled = MailExtraction.verify([event("Sicherwerk", .upcomingCharge, amount: "9 €", cycle: .monthly)], in: thanks).first
        #expect(settled?.kind == .charge && settled?.amount == nil)
        // A payment asked for by a deadline is still to come.
        let ask = document("Je tickets voor Strandklank zijn gereserveerd.\nBetaal € 60,00 binnen een week.\nBestelnummer: SK-1188",
                           subject: "Betaal je tickets", sender: "Strandklank <tickets@strandklank.example>")
        for paid in [nil, true] as [Bool?] {
            let upcoming = MailExtraction.verify([event("Strandklank", .charge, amount: "€ 60,00", paid: paid)], in: ask).first
            #expect(upcoming?.kind == .upcomingCharge && upcoming?.statedCycle == nil, "paid \(String(describing: paid))")
        }
        // A term until a date a year on is the period paid for.
        let term = document("Bedankt voor het verlengen van je reisverzekering.\nBetaald bedrag: € 89,00\nLooptijd: 12 maanden, tot 4 maart 2027.",
                            subject: "Je verzekering is verlengd", sender: "Wegwijs <service@wegwijs.example>")
        #expect(MailExtraction.verify([event("Wegwijs", .charge, amount: "€ 89,00", cycle: .monthly)], in: term).first?.statedCycle == .yearly)
    }

    // MARK: Round 8b

    @Test func aRenewalQuotePricesItsFullTermWhateverItsLabel() {
        let quotes: [(MailExtraction.Document, String, String, String)] = [
            (document("""
            Bonjour Claire,
            votre contrat Habitation n° HB-778120 arrive à échéance le 2 février 2027.
            Nous avons préparé votre devis de renouvellement : prime annuelle 412,80 €, ou 12 mensualités de 36,10 €.
            RENOUVELER MAINTENANT
            L'an dernier, vous avez payé par prélèvement.
            """, subject: "Votre devis de renouvellement", sender: "Azur Mutuelle <contrats@azurmutuelle.example>"),
             "412.80", "36,10 €", "2027-02-02"),
            (document("""
            Hallo Jonas,
            Ihre Hausratversicherung Nr. HV-20931 läuft am 15. Januar 2027 ab.
            Ihr Verlängerungsangebot: Jahresbeitrag 254,40 €, oder 12 Raten zu 22,90 €.
            JETZT VERLÄNGERN
            """, subject: "Ihr Verlängerungsangebot", sender: "Schildwacht <service@schildwacht.example>"),
             "254.40", "22,90 €", "2027-01-15"),
            (document("""
            Hi Priya,
            your home policy HP-40218 expires on 9 January 2027.
            We've prepared your renewal quote: annual premium £296.40, or 12 instalments of £26.10.
            RENEW NOW
            Last year you paid by bank transfer.
            """, subject: "Your renewal quote", sender: "Brookfield Cover <quotes@brookfieldcover.example>"),
             "296.40", "£26.10", "2027-01-09"),
            (document("""
            Hola Andrés,
            tu seguro de hogar vence el 20 de enero de 2027.
            Precio de renovación: 318,00 €, o 12 cuotas de 27,50 €.
            RENOVAR AHORA
            """, subject: "Tu presupuesto de renovación", sender: "Mutua Sierra <polizas@mutuasierra.example>"),
             "318.00", "27,50 €", "2027-01-20")
        ]
        for (doc, total, instalment, expiry) in quotes {
            let totalText = total.replacingOccurrences(of: ".", with: ",")
            for amount in [nil, instalment, totalText + " €", "£" + total] as [String?] {
                for kind in [MailEvidence.Kind.charge, .upcomingCharge, .other] {
                    let found = MailExtraction.verify([event(brand(doc), kind, amount: amount)], in: doc).first
                    #expect(found?.kind == .upcomingCharge && found?.amount == Decimal(string: total), "\(doc.subject) \(amount ?? "nil") \(kind)")
                    #expect(found?.statedCycle == .yearly && found?.nextChargeDate == day(expiry), "\(doc.subject) \(amount ?? "nil") \(kind)")
                }
            }
            let fallback = MailExtraction.fallback(for: doc).first
            #expect(fallback?.kind == .upcomingCharge && fallback?.nextChargeDate == day(expiry), "\(doc.subject) fallback")
        }
    }

    @Test func aCadenceWordInTheMerchantsNameStatesNoCycle() {
        let mails = [
            document("""
            Hi Ana,
            your membership of Harbor Monthly expires in 12 days. You can turn on automatic renewal in your account.
            Renew your membership
            """, subject: "Ana, your membership expires in 12 days", sender: "Harbor Monthly <members@harbormonthly.example>"),
            document("""
            Ciao Lucia,
            il tuo abbonamento a Il Settimanale del Borgo scade fra 10 giorni. Puoi attivare il rinnovo automatico dal tuo profilo.
            Rinnova l'abbonamento
            """, subject: "Lucia, il tuo abbonamento scade fra 10 giorni", sender: "Il Settimanale del Borgo <abbonamenti@settimanaledelborgo.example>"),
            document("""
            Bonjour Hugo,
            votre abonnement au Courrier Hebdomadaire expire dans 9 jours. Vous pouvez activer le renouvellement automatique dans votre espace.
            Renouveler mon abonnement
            """, subject: "Hugo, votre abonnement expire dans 9 jours", sender: "Le Courrier Hebdomadaire <abonnements@courrierhebdomadaire.example>")
        ]
        for (doc, next) in zip(mails, ["2026-03-16", "2026-03-14", "2026-03-13"]) {
            for cycle in [BillingCycle.weekly, .monthly, nil] as [BillingCycle?] {
                let found = MailExtraction.verify([event(brand(doc), .upcomingCharge, cycle: cycle)], in: doc).first
                #expect(found?.kind == .upcomingCharge && found?.nextChargeDate == day(next), "\(doc.subject) \(String(describing: cycle))")
                #expect(found?.statedCycle == nil, "\(doc.subject) \(String(describing: cycle))")
            }
        }
        // A cadence stated with the price still counts next to the name.
        let priced = document("""
        Hi Ana,
        your Harbor Monthly membership renews on 16 March 2026 at £8.00 per year.
        """, subject: "Your membership renews soon", sender: "Harbor Monthly <members@harbormonthly.example>")
        #expect(MailExtraction.verify([event("Harbor Monthly", .upcomingCharge, amount: "£8.00", cycle: .yearly)], in: priced).first?.statedCycle == .yearly)
    }

    @Test func aWelcomeThatItemisesAFirstMonthIsAnIntroductoryMonthlyStart() {
        let mails: [(MailExtraction.Document, String, String)] = [
            (document("""
            Hoi Daan,
            welkom bij de club! Als je kiest voor een jaarlidmaatschap, krijg je een sporttas cadeau.

            JOUW LIDMAATSCHAP
            Datum: 02-12-2026
            Basis eerste maand: € 24,95
            Eenmalig inschrijfgeld: € 0
            TOTAAL: € 24,95
            waarvan btw 21%: € 4,33
            """, subject: "Welkom bij Sportschool Kracht", sender: "Sportschool Kracht <welkom@sportschoolkracht.example>"), "€ 24,95", "24.95"),
            (document("""
            Ciao Giulia,
            benvenuta in palestra! Se scegli l'abbonamento annuale, ti regaliamo una borraccia.

            IL TUO ABBONAMENTO
            Data: 02/12/2026
            Base primo mese: 29,90 €
            Quota di iscrizione una tantum: 0 €
            TOTALE: 29,90 €
            di cui IVA 22%: 5,39 €
            """, subject: "Benvenuta in Palestra Vigore", sender: "Palestra Vigore <ciao@palestravigore.example>"), "29,90 €", "29.90"),
            (document("""
            Hi Leo,
            welcome to the club! If you go for an annual membership, we'll give you a free towel.

            YOUR MEMBERSHIP
            Date: 02/12/2026
            Basic first month: $34.00
            One-off joining fee: $0
            TOTAL: $34.00
            incl. tax: $2.80
            """, subject: "Welcome to Pulse Fitness", sender: "Pulse Fitness <hello@pulsefitness.example>"), "$34.00", "34.00")
        ]
        for (doc, amount, value) in mails {
            for kind in [MailEvidence.Kind.started, .charge, .other] {
                for cycle in [nil, BillingCycle.yearly] as [BillingCycle?] {
                    let found = MailExtraction.verify([event(brand(doc), kind, amount: amount, cycle: cycle)], in: doc).first
                    #expect(found?.kind == .started && found?.amount == Decimal(string: value), "\(doc.subject) \(kind) \(String(describing: cycle))")
                    #expect(found?.isIntroductoryAmount == true && found?.statedCycle == .monthly, "\(doc.subject) \(kind) \(String(describing: cycle))")
                }
            }
        }
    }

    @Test func aPayoutToTheReadersAccountIsNeverACharge() {
        let payouts = [
            ("Hemos transferido 48,75 € a tu cuenta", "Hola Lucía, hemos transferido 48,75 € a tu cuenta bancaria por tus ventas de octubre. El dinero llegará en 1-3 días hábiles.", "48,75 €"),
            ("Your money is on the move", "Hi Kim, we've sent $48.75 to your bank account for your October sales. It should arrive in 1-3 business days.", "$48.75"),
            ("Votre virement", "Bonjour Inès, nous avons viré 48,75 € sur votre compte bancaire pour vos ventes d'octobre.", "48,75 €"),
            ("Deine Auszahlung", "Hallo Ben, wir haben 48,75 € auf dein Bankkonto überwiesen – für deine Verkäufe im Oktober.", "48,75 €"),
            ("Il tuo accredito", "Ciao Sara, abbiamo accreditato 48,75 € sul tuo conto per le tue vendite di ottobre.", "48,75 €"),
            ("Je geld is onderweg", "Hoi Bram, we hebben € 48,75 naar je rekening overgemaakt voor je verkopen in oktober.", "€ 48,75"),
            ("A sua transferência", "Olá Rui, transferimos 48,75 € para a sua conta pelas suas vendas de outubro.", "48,75 €"),
            ("This week's earnings", "Hi Kim, we've paid out $48.75 for your earnings this week.", "$48.75")
        ]
        for (subject, body, amount) in payouts {
            let doc = document(body, subject: subject, sender: "Mercato Lume <payouts@mercatolume.example>")
            #expect(MailExtraction.paysTheReader(doc), "\(subject)")
            for kind in [MailEvidence.Kind.charge, .upcomingCharge] {
                #expect(MailExtraction.verify([event("Mercato Lume", kind, amount: amount)], in: doc).allSatisfy { $0.kind == .other }, "\(subject) \(kind)")
            }
        }
        // Money taken from the reader's account stays a charge.
        for body in ["Wir haben 9,99 € von deinem Konto abgebucht.", "We've charged $9.99 to your card for your Plus plan.",
                     "Hemos cargado 9,99 € en tu cuenta por tu suscripción.", "Abbiamo addebitato 9,99 € sul tuo conto per il tuo abbonamento."] {
            #expect(!MailExtraction.paysTheReader(document(body, subject: "Receipt", sender: "Mercato Lume <billing@mercatolume.example>")), "\(body)")
        }
    }

    @Test func aProductNamedOnlyInACrossSellIsNeverTheEventsProduct() {
        let mails: [(MailExtraction.Document, String, String, String?)] = [
            (document("""
            Hi Tom, thanks for renewing your contents insurance with Brookfield Cover!
            Your policy runs from 1 April 2026.
            Policy no. BC-2231-77
            Seen this?
            Bike cover from £6.50 a month
            Get a quote
            """, subject: "Your renewal is confirmed", sender: "Brookfield Cover <policies@brookfieldcover.example>"), "Bike cover", "£6.50", "contents insurance"),
            (document("""
            Hoi Eva, bedankt voor het verlengen van je reisverzekering bij Polder Polis!
            Je polis loopt vanaf 1 april 2026.
            Polisnummer PP-88120
            Al gezien?
            Uitvaartverzekering vanaf € 5,20 per maand
            Bereken je premie
            """, subject: "Je verlenging is bevestigd", sender: "Polder Polis <service@polderpolis.example>"), "Uitvaartverzekering", "€ 5,20", "reisverzekering"),
            (document("""
            Bonjour Léa, merci d'avoir renouvelé votre assurance habitation avec Azur Mutuelle !
            Votre contrat court à partir du 1er avril 2026.
            Contrat n° AM-55017
            Assurance animaux
            Protégez votre chien à partir de 8 € par mois
            Demander un devis
            """, subject: "Votre renouvellement est confirmé", sender: "Azur Mutuelle <contrats@azurmutuelle.example>"), "Assurance animaux", "8 €", "assurance habitation")
        ]
        for (doc, offer, price, own) in mails {
            for amount in [price, nil] as [String?] {
                let found = MailExtraction.verify([event(brand(doc), .charge, amount: amount, product: offer, cycle: .monthly)], in: doc)
                #expect(found.count == 1 && found.first?.kind == .charge && found.first?.amount == nil, "\(doc.subject) \(amount ?? "nil")")
                #expect(found.first?.product == nil || found.first?.product == own, "\(doc.subject) \(found.first?.product ?? "nil")")
                #expect(found.first?.merchant.name == brand(doc), "\(doc.subject)")
            }
            // The renewed product the model names is kept.
            let named = MailExtraction.verify([event(brand(doc), .charge, product: own)], in: doc).first
            #expect(named?.product == own, "\(doc.subject) own")
        }
    }


    // MARK: Round 8b, live scan additions

    /// A one-page PDF whose text layer is `text`, as a MIME attachment part.
    private func pdfPart(_ text: String, name: String) -> String {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attributed), CFRange(location: 0, length: 0),
                                             CGPath(rect: box.insetBy(dx: 40, dy: 40), transform: nil), nil)
        CTFrameDraw(frame, context)
        context.endPDFPage()
        context.closePDF()
        return "Content-Type: application/pdf; name=\"\(name)\"\nContent-Disposition: attachment; filename=\"\(name)\"\n" +
            "Content-Transfer-Encoding: base64\n\n" + (data as Data).base64EncodedString(options: .lineLength76Characters)
    }

    private func mailWithPDFs(_ body: String, subject: String, sender: String, pdfs: [(name: String, text: String)]) -> MailExtraction.Document {
        let parts = ["Content-Type: text/plain; charset=utf-8\n\n" + body] + pdfs.map { pdfPart($0.text, name: $0.name) }
        let source = "From: \(sender)\nTo: reader@example.test\nSubject: \(subject)\nMIME-Version: 1.0\n" +
            "Content-Type: multipart/mixed; boundary=\"part\"\n\n" + parts.map { "--part\n" + $0 + "\n" }.joined() + "--part--\n"
        return MailExtraction.Document(BillingMessage(subject: subject, sender: sender, body: body, source: source), date: messageDate, messageID: "m1")
    }

    @Test func aPurchaseConfirmedWithItsContractAttachedIsAChargeAtTheContractsPremium() {
        let english = mailWithPDFs("""
        Hi Owen, thank you for choosing Lantern Insurance! We're delighted to welcome you and confirm that your policy will be active from 29 June 2026.
        # Car policy KX19 ABC
        * Policy no. LIP000000123
        * Start date 29 June 2026
        Home and Family
        *Protect your home and family from £76*
        A quote in minutes and 10% off
        # Attached
        - Your policy certificate
        - Your policy contract, to sign and return
        * Rate of £76 valid since October 2023 and subject to the following conditions
        """, subject: "Policy purchased successfully! Print your certificate.", sender: "Lantern Insurance <noreply@lanterninsurance.example>",
        pdfs: [("Certificate.pdf", "Certificate of insurance\nPolicy no. LIP000000123\nVehicle KX19 ABC"),
               ("Policy_contract.pdf", "LANTERN INSURANCE - Policy contract\nPolicy no. LIP000000123\nVehicle KX19 ABC\nPeriod of cover: 29/06/2026 - 29/06/2027\nGross annual premium £351.45\nInstalments: 1")])
        let spanish = mailWithPDFs("""
        Hola Pablo, ¡gracias por elegir Seguros Brisa! Nos alegra darte la bienvenida y te confirmamos que tu póliza estará activa desde el 29 de junio de 2026.
        # Póliza de coche 1234 KLM
        * Póliza n.º SBR000000456
        * Fecha de efecto 29 de junio de 2026
        Hogar y Familia
        *Protege tu hogar y tu familia desde 76 €*
        Presupuesto en pocos minutos y 10% de descuento
        # Adjuntos
        - El certificado de la póliza
        - El contrato de la póliza, para firmar y devolver
        * Tarifa de 76 € vigente desde octubre de 2023 y sujeta a las siguientes condiciones
        """, subject: "¡Póliza contratada con éxito! Imprime tu certificado.", sender: "Seguros Brisa <hola@segurosbrisa.example>",
        pdfs: [("Contrato_de_poliza.pdf", "SEGUROS BRISA - Contrato de póliza\nPóliza n.º SBR000000456\nPeríodo de cobertura: 29/06/2026 - 29/06/2027\nPrima anual bruta 351,45 €\nFraccionamiento: 1 pago")])
        for (doc, offer, currency) in [(english, "£76", "GBP"), (spanish, "76 €", "EUR")] {
            #expect(doc.lines.contains { $0.contains("351") }, "\(doc.subject) reads the contract")
            for amount in [nil, offer, currency == "GBP" ? "£351.45" : "351,45 €"] as [String?] {
                for kind in [MailEvidence.Kind.charge, .upcomingCharge] {
                    let found = MailExtraction.verify([event(brand(doc), kind, amount: amount, cycle: .monthly)], in: doc)
                    #expect(found.count == 1 && found.first?.kind == .charge && found.first?.amount == Decimal(string: "351.45"),
                            "\(doc.subject) \(amount ?? "nil") \(kind)")
                    #expect(found.first?.currency == currency && found.first?.statedCycle == .yearly && found.first?.merchant.name == brand(doc),
                            "\(doc.subject) \(amount ?? "nil") \(kind)")
                }
            }
        }
    }

    @Test func aRenewalBoughtWithItsContractAttachedTakesThePremiumAndWithoutItStaysAmountless() {
        let body = """
        Bonjour Léo, merci d'avoir renouvelé votre contrat auto avec Azur Mutuelle !
        Votre contrat sera actif à partir du 29 juin 2026.
        # Renouvellement auto AB-123-CD
        * Contrat n° AZM000000789
        Habitation
        *Protégez votre logement à partir de 9 € par mois*
        * Tarif mensuel de 9 € en vigueur depuis janvier 2024
        """
        let sender = "Azur Mutuelle <contrats@azurmutuelle.example>"
        let withContract = mailWithPDFs(body, subject: "Renouvellement acheté avec succès", sender: sender,
                                        pdfs: [("Contrat_renouvellement.pdf", "AZUR MUTUELLE - Contrat\nContrat n° AZM000000789\nPériode : 29/06/2026 - 29/06/2027\nPrime annuelle TTC 298,20 €")])
        let bare = document(body, subject: "Renouvellement acheté avec succès", sender: sender)
        for amount in [nil, "9 €"] as [String?] {
            let priced = MailExtraction.verify([event(brand(bare), .charge, amount: amount, cycle: .monthly)], in: withContract).first
            #expect(priced?.kind == .charge && priced?.amount == Decimal(string: "298.20") && priced?.statedCycle == .yearly, "\(amount ?? "nil")")
            let amountless = MailExtraction.verify([event(brand(bare), .charge, amount: amount, cycle: .monthly)], in: bare).first
            #expect(amountless?.kind == .charge && amountless?.amount == nil && amountless?.statedCycle == nil, "\(amount ?? "nil")")
        }
    }

    @Test func anAmountlessEventTakesNoCycleFromAnOfferAndKeepsTheOneItsOwnSentenceStates() {
        let german = document("""
        Guten Tag Frau Berger, vielen Dank, dass Sie Ihre Kfz-Versicherung bei Wegwarte verlängert haben!
        Vertragsnummer WW-551203
        Schon gesehen? Unfallschutz ab 4,90 € im Monat*
        * Monatlicher Tarif von 4,90 € gültig seit Januar 2024
        """, subject: "Ihre Verlängerung ist bestätigt", sender: "Wegwarte Versicherung <service@wegwarte.example>")
        let english = document("""
        Hi Nell, thanks for renewing your boat cover with Tidewell!
        Policy no. TW-88412
        Travel cover from £3 a month*
        *Monthly rate of £3 since January 2024
        """, subject: "Your renewal is confirmed", sender: "Tidewell <cover@tidewell.example>")
        for (doc, offer) in [(german, "4,90 €"), (english, "£3")] {
            for amount in [nil, offer] as [String?] {
                let found = MailExtraction.verify([event(brand(doc), .charge, amount: amount, cycle: .monthly)], in: doc).first
                #expect(found?.kind == .charge && found?.amount == nil && found?.statedCycle == nil, "\(doc.subject) \(amount ?? "nil")")
            }
        }
        let germanYear = document(german.lines.joined(separator: "\n").replacingOccurrences(of: "verlängert haben!", with: "für ein weiteres Jahr verlängert haben!"),
                                  subject: german.subject, sender: german.sender)
        let englishYear = document(english.lines.joined(separator: "\n").replacingOccurrences(of: "boat cover", with: "boat cover for another year"),
                                   subject: english.subject, sender: english.sender)
        for doc in [germanYear, englishYear] {
            let found = MailExtraction.verify([event(brand(doc), .charge, cycle: .monthly)], in: doc).first
            #expect(found?.kind == .charge && found?.amount == nil && found?.statedCycle == .yearly, "\(doc.lines.first ?? "")")
        }
    }

    @Test func aLongDigestMentioningItsSubscribersIsNoLifecycleEvent() {
        let italianHeadlines = (1...70).map { "Notizia \($0): il consiglio comunale discute il bilancio del quartiere \($0) e le nuove piste ciclabili" }
        let italian = document((["Buongiorno, ecco le notizie di oggi."] + italianHeadlines.prefix(30) +
            ["News★: NOVITÀ articolo a pagamento, accessibile gratuitamente per i nostri abbonati",
             "Sciopero dei trasporti: cancellati 200 voli e annullati i treni regionali"] + italianHeadlines.suffix(40) +
            ["Non vuoi più ricevere questa newsletter? Annulla l'iscrizione"]).joined(separator: "\n"),
            subject: "Il quotidiano del mattino", sender: "Gazzetta del Colle <newsletter@gazzettadelcolle.example>")
        let englishHeadlines = (1...70).map { "Story \($0): council weighs plans for district \($0) as cycle lanes expand" }
        let english = document((["Good morning, here is today's briefing."] + englishHeadlines.prefix(30) +
            ["New: premium article, free to read for our subscribers",
             "Rail strike: 200 flights cancelled and regional services suspended"] + englishHeadlines.suffix(40) +
            ["Unsubscribe from this newsletter"]).joined(separator: "\n"),
            subject: "The Morning Brief", sender: "Riverside Courier <briefing@riversidecourier.example>")
        for doc in [italian, english] {
            for kind in [MailEvidence.Kind.cancelled, .ended, .started] {
                let found = MailExtraction.evidence(for: doc, proposed: [event(brand(doc), kind)])
                #expect(found.allSatisfy { $0.kind == .other }, "\(doc.subject) \(kind)")
            }
        }
        // The reader's own cancellation still counts, however short the mail.
        let own = document("Hi Dana, your subscription has been cancelled. You keep access until 31 March 2026.",
                           subject: "Subscription update", sender: "Riverside Courier <billing@riversidecourier.example>")
        #expect(MailExtraction.evidence(for: own, proposed: [event("Riverside Courier", .cancelled)]).first?.kind == .cancelled)
    }

    @Test func aFirstPeriodLabelInTheCellAboveItsAmountIsIntroductory() {
        let english = document("""
        Welcome to Corefit Studio!
        YOUR MEMBERSHIP
        Date: 29/08/2026

        Description:

        Amount:

        basic first period of 4 weeks:

        £9.99

        One-off:

        Joining fee:

        £0

        TOTAL:

        £9.99
        """, subject: "Welcome to Corefit Studio", sender: "Corefit Studio <hello@corefitstudio.example>")
        let spanish = document("""
        ¡Bienvenido a Gimnasio Ola!
        TU SUSCRIPCIÓN
        Fecha: 29/08/2026

        Descripción:

        Importe:

        básico primer periodo de 4 semanas:

        9,99 €

        Pago único:

        Cuota de inscripción:

        0 €

        TOTAL:

        9,99 €
        """, subject: "Bienvenido a Gimnasio Ola", sender: "Gimnasio Ola <hola@gimnasioola.example>")
        for (doc, amount) in [(english, "£9.99"), (spanish, "9,99 €")] {
            for cycle in [nil, BillingCycle.monthly] as [BillingCycle?] {
                let found = MailExtraction.verify([event(brand(doc), .started, amount: amount, cycle: cycle)], in: doc).first
                #expect(found?.kind == .started && found?.amount == Decimal(string: "9.99"), "\(doc.subject) \(String(describing: cycle))")
                #expect(found?.isIntroductoryAmount == true && found?.statedCycle == .everyFourWeeks, "\(doc.subject) \(String(describing: cycle))")
            }
        }
    }

    @Test func aGuideToCancellingIsEditorialAndOnlyACompletedCancellationCounts() {
        let sender = "Retenova <notizie@retenova.example>"
        let guides = [
            document("""
            Guida pratica alla disdetta e recesso da contratto
            Vuoi disdire la pay-tv, il telefono o la palestra? Ecco come fare: invia una raccomandata o una PEC entro i termini del tuo contratto.
            Ricorda di indicare il codice cliente e di conservare la ricevuta.
            Per alcuni servizi la disdetta ha effetto dopo 30 giorni.
            Non vuoi più ricevere questa newsletter? Annulla l'iscrizione
            """, subject: "Guida pratica alla disdetta e recesso da contratto", sender: sender),
            document("""
            Comment résilier un contrat ?
            Box internet, salle de sport, télévision payante : voici comment résilier votre contrat en trois étapes.
            Envoyez une lettre recommandée et gardez l'accusé de réception.
            Se désabonner
            """, subject: "Comment résilier un abonnement en 3 étapes", sender: "Réseau Vif <lettre@reseauvif.example>"),
            document("""
            Kündigung: so geht's
            Ob Fitnessstudio, Pay-TV oder Handyvertrag – so kündigen Sie Ihren Vertrag fristgerecht.
            Schicken Sie die Kündigung per Einschreiben und notieren Sie Ihre Kundennummer.
            Newsletter abbestellen
            """, subject: "Kündigung: so geht's richtig", sender: "Netzwerk Nord <news@netzwerknord.example>"),
            document("""
            Cómo darse de baja de un contrato
            Gimnasio, televisión de pago o telefonía: así puedes cancelar tu contrato paso a paso.
            Envía un burofax y guarda el justificante.
            Darse de baja de este boletín
            """, subject: "Cómo cancelar un contrato sin complicaciones", sender: "Red Clara <boletin@redclara.example>")
        ]
        for doc in guides {
            #expect(MailExtraction.framesLifecycleAsTopic(doc), "\(doc.subject)")
            #expect(MailExtraction.evidence(for: doc, proposed: [event(brand(doc), .cancelled, product: "pay-tv")]).allSatisfy { $0.kind == .other }, "\(doc.subject)")
            #expect(MailExtraction.evidence(for: doc, proposed: nil).allSatisfy { $0.kind == .other }, "\(doc.subject) fallback")
        }
        let confirmations = [
            document("Ciao Marta, abbiamo ricevuto la tua disdetta per il contratto n. RN-55120: il servizio cesserà il 30 aprile 2026.",
                     subject: "Conferma della tua disdetta", sender: sender),
            document("Hallo Jan, Ihre Kündigung wurde bestätigt. Vertragsnummer NN-20931, Vertragsende 30.04.2026.",
                     subject: "Bestätigung Ihrer Kündigung", sender: "Netzwerk Nord <service@netzwerknord.example>")
        ]
        for doc in confirmations {
            #expect(MailExtraction.evidence(for: doc, proposed: [event(brand(doc), .cancelled)]).first?.kind == .cancelled, "\(doc.subject)")
        }
    }


    // MARK: Round 9

    private func gated(_ doc: MailExtraction.Document) -> Bool {
        if case .model = MailExtraction.gate(doc) { return false }
        return true
    }

    private static let filler = (1...14).map { "Informazioni utili n. \($0): consulta la sezione assistenza del sito per tutte le domande frequenti." }
        .joined(separator: "\n")

    @Test func anIssuedInvoiceIsBillingEvidenceTheGateNeverDrops() {
        let italian = document("""
        Gentile cliente,
        ti informiamo che è stata emessa la fattura n. TF86913679 relativa alla tua linea.
        La fattura è disponibile nell'area clienti.
        \(Self.filler)
        Non vuoi più ricevere queste comunicazioni? Annulla l'iscrizione
        """, subject: "Emissione fattura n. TF86913679", sender: "Linea Viva <fatture@lineaviva.example>")
        let german = document("""
        Guten Tag,
        Ihre Rechnung Nr. R-2026-0412 liegt bereit.
        Rechnungsbetrag: 39,90 €, fällig am 15.03.2026.
        Sie finden sie in Ihrem Kundenkonto.
        """, subject: "Ihre Rechnung Nr. R-2026-0412 liegt bereit", sender: "Netzwerk Nord <rechnung@netzwerknord.example>")
        for doc in [italian, german] {
            #expect(MailExtraction.issuesBill(doc) && !gated(doc), "\(doc.subject)")
            for kind in [MailEvidence.Kind.other, .charge, .upcomingCharge] {
                let found = MailExtraction.verify([event(brand(doc), kind, amount: doc.subject == german.subject ? "39,90 €" : nil)], in: doc).first
                #expect(found?.kind == .upcomingCharge && found?.merchant.name == brand(doc), "\(doc.subject) \(kind)")
                if doc.subject == german.subject { #expect(found?.amount == Decimal(string: "39.90") && found?.nextChargeDate == day("2026-03-15"), "\(kind)") }
            }
            #expect(MailExtraction.fallback(for: doc).first?.kind == .upcomingCharge, "\(doc.subject) fallback")
        }
    }

    @Test func anIssuedPolicyIsTheSettledPurchase() {
        let italian = document("""
        Ciao Giulia,
        la tua polizza è stata emessa ed è attiva dal 7 marzo 2026.
        Trovi tutti i documenti nella tua area riservata.
        \(Self.filler)
        Non vuoi più ricevere queste comunicazioni? Annulla l'iscrizione
        """, subject: "Giulia, la tua polizza è stata emessa", sender: "Assicura Nove <polizze@assicuranove.example>")
        let english = document("""
        Hi Sam,
        your policy has been issued and is active from 7 March 2026.
        You'll find all documents in your account.
        Unsubscribe
        """, subject: "Sam, your policy has been issued", sender: "Harbor Mutual <policies@harbormutual.example>")
        for doc in [italian, english] {
            #expect(MailExtraction.statesIssuedPolicy(doc) && !gated(doc), "\(doc.subject)")
            for kind in [MailEvidence.Kind.other, .upcomingCharge, .charge] {
                let found = MailExtraction.verify([event(brand(doc), kind)], in: doc).first
                #expect(found?.kind == .charge && found?.amount == nil && found?.merchant.name == brand(doc), "\(doc.subject) \(kind)")
            }
            #expect(MailExtraction.fallback(for: doc).first?.kind == .charge, "\(doc.subject) fallback")
        }
    }

    @Test func aNewPolicysDocumentsAreAStartAtTheContractsPremium() {
        let italian = mailWithPDFs("""
        Gentile cliente,
        in allegato trovi la documentazione della tua polizza firmata digitalmente.
        \(Self.filler)
        Non vuoi più ricevere queste comunicazioni? Annulla l'iscrizione
        """, subject: "Polizza Domus Casa & Servizi n. 39492/148/214928336/0", sender: "Domus Assicurazioni <firma@domusassicurazioni.example>",
        pdfs: [("Contratto_polizza.pdf", "DOMUS ASSICURAZIONI - Contratto di polizza n. 39492/148/214928336/0\nPremio annuo lordo € 412,00\nPeriodo di copertura: 01/04/2026 - 01/04/2027\nFrazionamento: annuale")])
        let english = mailWithPDFs("""
        Dear customer,
        please find attached the signed documents of your policy.
        Unsubscribe
        """, subject: "Policy Harbor Home Plus no. 55120/88/0", sender: "Harbor Mutual <esign@harbormutual.example>",
        pdfs: [("Policy_contract.pdf", "HARBOR MUTUAL - Policy contract no. 55120/88/0\nGross annual premium £288.40\nPeriod of cover: 01/04/2026 - 01/04/2027")])
        for (doc, premium) in [(italian, "412.00"), (english, "288.40")] {
            #expect(MailExtraction.enrolsContract(doc) && !gated(doc), "\(doc.subject)")
            for kind in [MailEvidence.Kind.other, .charge] {
                let found = MailExtraction.verify([event(brand(doc), kind)], in: doc).first
                #expect(found?.kind == .started && found?.amount == Decimal(string: premium) && found?.statedCycle == .yearly, "\(doc.subject) \(kind)")
            }
            let fallback = MailExtraction.fallback(for: doc).first
            #expect(fallback?.kind == .started && fallback?.amount == Decimal(string: premium), "\(doc.subject) fallback")
        }
        // Consent to electronic signature alone is not a policy.
        let consent = document("Gentile cliente, hai aderito al servizio di Firma Elettronica Avanzata. Potrai firmare i documenti online.",
                               subject: "Adesione al servizio di Firma Elettronica Avanzata", sender: "Domus Assicurazioni <firma@domusassicurazioni.example>")
        #expect(!MailExtraction.enrolsContract(consent))
        #expect(MailExtraction.evidence(for: consent, proposed: [event("Domus Assicurazioni", .other)]).allSatisfy { $0.kind == .other })
    }

    @Test func anOfferToStartSomethingIsNeverABillingEvent() {
        let offers = [
            document("Ascolta milioni di brani senza pubblicità.\n3 mesi a 0,99 €/mese, poi 9,99 €/mese. Disdici quando vuoi.\nApprofitta ora",
                     subject: "3 mesi di Sonaro a 0,99 €/mese: approfitta ora", sender: "Mercatino <promotion-it@mercatino.example>"),
            document("Watch thousands of films.\nTry Streamly free for 60 days, then $9.99/month. Cancel anytime.\nClaim your offer",
                     subject: "Exclusive offer: 60 days free", sender: "Shopnest <offers@shopnest.example>"),
            document("Per te che sei cliente: 18 euro di sconto al mese sul canone se attivi l'offerta Fibra Max.\nScopri di più",
                     subject: "18€ di sconto ogni mese in bolletta!", sender: "Linea Viva <news@lineaviva.example>"),
            document("Als Kundin bekommst du 10 € Rabatt im Monat auf deine Grundgebühr, wenn du jetzt zu Glasfaser Max wechselst.\nJetzt wechseln",
                     subject: "10 € Rabatt jeden Monat auf deine Rechnung", sender: "Netzwerk Nord <newsletter@netzwerknord.example>"),
            document("Ascolta la playlist Estate per 3 ore questo mese e ricevi 5 € di credito.\nScopri la playlist",
                     subject: "5€ se ascolti la playlist Estate", sender: "Melodia <ciao@melodia.example>"),
            document("Escucha la lista Verano durante 3 horas este mes y recibe 5 € de saldo.\nDescubre la lista",
                     subject: "5 € si escuchas la lista Verano", sender: "Melodia <hola@melodia.example>")
        ]
        for doc in offers {
            #expect(MailExtraction.isPromotion(doc), "\(doc.subject)")
            for kind in [MailEvidence.Kind.upcomingCharge, .charge, .started] {
                for amount in ["9,99 €", nil] as [String?] {
                    #expect(MailExtraction.evidence(for: doc, proposed: [event(brand(doc), kind, amount: amount, cycle: .monthly)])
                        .allSatisfy { $0.kind == .other && $0.amount == nil }, "\(doc.subject) \(kind)")
                }
            }
            #expect(MailExtraction.fallback(for: doc).allSatisfy { $0.kind == .other }, "\(doc.subject) fallback")
        }
        // A payment the reader made stays a charge whatever the address.
        let paid = document("Thanks for your payment.\nStreamly monthly plan $9.99\nTotal paid: $9.99\nTry our family plan free for 30 days, then $14.99/month.",
                            subject: "Your receipt", sender: "Shopnest <offers@shopnest.example>")
        #expect(!MailExtraction.isPromotion(paid))
        #expect(MailExtraction.verify([event("Shopnest", .charge, amount: "$9.99", cycle: .monthly)], in: paid).first?.kind == .charge)
    }

    @Test func aCancelledOrderOrPaymentIsNoSubscriptionEvent() {
        let orders = [
            document("Ciao Luca, il tuo ordine n°406-4640141-4326729 è stato annullato. Non ti verrà addebitato nulla.",
                     subject: "Il tuo ordine www.mercatino.example è stato annullato", sender: "Mercatino <ordini@mercatino.example>"),
            document("Il pagamento di 24,90 € a NEGOZIO ROSSI S.R.L. è stato annullato.",
                     subject: "Il pagamento a NEGOZIO ROSSI S.R.L. è stato annullato", sender: "Portafoglio <noreply@portafoglio.example>"),
            document("Hi Kim, your order #112-5530 has been cancelled. You have not been charged.",
                     subject: "Your order has been cancelled", sender: "Shopnest <orders@shopnest.example>"),
            document("Il tuo pagamento per l'ordine n. 7781 è stato respinto. Riprova con un altro metodo.",
                     subject: "Il tuo pagamento è stato respinto", sender: "Mercatino <ordini@mercatino.example>")
        ]
        for doc in orders {
            for kind in [MailEvidence.Kind.cancelled, .paymentFailed, .ended] {
                #expect(MailExtraction.evidence(for: doc, proposed: [event(brand(doc), kind, product: "Ordine n°406-4640141-4326729")])
                    .allSatisfy { $0.kind == .other }, "\(doc.subject) \(kind)")
            }
            #expect(MailExtraction.fallback(for: doc).allSatisfy { $0.kind == .other }, "\(doc.subject) fallback")
        }
        // A payment the model read as a charge, its subject saying it was reversed.
        let reversed = document("Deine Zahlung über 18,00 € an BUCHLADEN GMBH wurde storniert.", subject: "Zahlung an BUCHLADEN GMBH storniert",
                                sender: "Geldbeutel <service@geldbeutel.example>")
        #expect(MailExtraction.verify([event("BUCHLADEN GMBH", .charge, amount: "18,00 €")], in: reversed).allSatisfy { $0.kind == .other })
        let subscription = document("Ciao Luca, il tuo abbonamento Sonaro Plus è stato annullato. Potrai ascoltare fino al 31 marzo 2026.",
                                    subject: "Il tuo abbonamento è stato annullato", sender: "Sonaro <ciao@sonaro.example>")
        #expect(MailExtraction.verify([event("Sonaro", .cancelled)], in: subscription).first?.kind == .cancelled)
    }

    @Test func aMembershipRenewalIsOneEventForTheMembershipNotItsBenefits() {
        let italian = document("""
        Ciao Luca, è passato quasi un anno! La tua iscrizione a Prime si rinnoverà automaticamente il 9 gennaio 2027.
        Con Prime hai spedizioni illimitate, streaming illimitato di film e serie TV su Prime Video, musica senza pubblicità con Music Prime.
        """, subject: "Il rinnovo della tua iscrizione a Prime", sender: "Mercatino Prime <prime@mercatino.example>")
        let english = document("""
        Hi Kim, it's been almost a year! Your Plus membership renews automatically on 9 January 2027.
        With Plus you get free delivery, films and series on Plus Video and ad-free music with Shopnest Music Plus.
        """, subject: "Your Plus membership renews soon", sender: "Shopnest Plus <plus@shopnest.example>")
        for (doc, benefits, membership) in [(italian, ["Mercatino Music Prime", "Mercatino Prime · Prime Video"], "Prime"),
                                            (english, ["Shopnest Music Plus", "Shopnest Plus · Plus Video"], "Plus")] {
            let found = MailExtraction.verify(benefits.map { event($0, .upcomingCharge, product: $0, cycle: .yearly, next: "9 January 2027") }, in: doc)
            #expect(found.count == 1 && found.first?.kind == .upcomingCharge && found.first?.merchant.name == brand(doc), "\(doc.subject) \(found.map(\.merchant.name))")
            #expect(found.first?.product == membership && found.first?.statedCycle == .yearly && found.first?.nextChargeDate == day("2027-01-09"),
                    "\(doc.subject) \(found.first?.product ?? "nil")")
        }
    }

    @Test func thePetOrPersonABoxIsForIsNeverTheProduct() {
        let italian = document("Ciao Sara, il tuo abbonamento è stato rinnovato correttamente. Luna tornerà presto a leccarsi i baffi con la sua prossima consegna.",
                               subject: "Abbonamento rinnovato correttamente ✅", sender: "Ciotola Felice <ciao@ciotolafelice.example>")
        let english = document("Hi Tom, your subscription has been renewed. Max's box is on its way, packed with his favourite treats.",
                               subject: "Subscription renewed ✅", sender: "Happy Bowl <hello@happybowl.example>")
        let french = document("Bonjour Léa, votre abonnement a été renouvelé. La box de Moka arrive bientôt.",
                              subject: "Abonnement renouvelé ✅", sender: "Gamelle Joyeuse <bonjour@gamellejoyeuse.example>")
        for (doc, pet) in [(italian, "Luna"), (english, "Max"), (french, "Moka")] {
            let found = MailExtraction.verify([event(brand(doc), .charge, product: pet)], in: doc).first
            #expect(found?.kind == .charge && found?.amount == nil && found?.product == nil, "\(doc.subject) \(found?.product ?? "nil")")
        }
    }

    // MARK: Round 9b

    @Test func aSettledPurchaseWinsOverItsCrossSellInEveryLanguage() {
        let mails = [
            document("""
            Hi Robin,
            thank you for choosing Coverwell! We're delighted to welcome you and confirm your policy will be active from 14 January 2027.

            # Car policy KX19 ABC
            * Policy no. CW-55120093
            * Start date 14 January 2027

            Home & Family
            Protect your home from £6 a month*
            Get a quote in minutes.

            Attached: your certificate and your policy contract to sign and return.
            * Rate of £6 valid from October 2026 and subject to conditions.
            """, subject: "Policy purchased successfully - print your certificate", sender: "Coverwell <policies@coverwell.example>"),
            document("""
            Bonjour Camille,
            merci d'avoir choisi Abri Sûr ! Nous sommes ravis de vous accueillir et vous confirmons que votre contrat sera actif à partir du 14 janvier 2027.
            # Contrat auto AB-123-CD
            * Contrat n° AS-77120
            Habitation
            Protégez votre logement à partir de 6 € par mois*
            Obtenez un devis en quelques minutes.
            * Tarif de 6 € valable depuis octobre 2026, sous conditions.
            """, subject: "Contrat souscrit avec succès - imprimez votre attestation", sender: "Abri Sûr <contrats@abrisur.example>"),
            document("""
            Hallo Lena,
            danke, dass Sie sich für Schutzhafen entschieden haben! Wir bestätigen, dass Ihre Police ab dem 14. Januar 2027 aktiv ist.
            # Kfz-Versicherung HH-AB 123
            * Police Nr. SH-88120
            Hausrat
            Schützen Sie Ihr Zuhause ab 6 € im Monat*
            Angebot in wenigen Minuten.
            * Tarif von 6 € gültig seit Oktober 2026, unter Bedingungen.
            """, subject: "Versicherung erfolgreich abgeschlossen – Nachweis drucken", sender: "Schutzhafen <policen@schutzhafen.example>"),
            document("""
            Hola Diego,
            ¡gracias por elegir Amparo Seguros! Te confirmamos que tu póliza estará activa desde el 14 de enero de 2027.
            # Póliza de coche 1234 KLM
            * Póliza n.º AM-55017
            Hogar
            Protege tu hogar desde 6 € al mes*
            Pide presupuesto en minutos.
            * Tarifa de 6 € vigente desde octubre de 2026, sujeta a condiciones.
            """, subject: "Póliza contratada con éxito - imprime tu certificado", sender: "Amparo Seguros <polizas@amparoseguros.example>"),
            document("""
            Hoi Sem,
            bedankt voor het kiezen van Dekking Direct! We bevestigen dat je polis actief is vanaf 14 januari 2027.
            # Autoverzekering 12-ABC-3
            * Polisnummer DD-22019
            Woonhuis
            Bescherm je huis vanaf € 6 per maand*
            Vraag binnen enkele minuten een offerte aan.
            * Tarief van € 6 geldig sinds oktober 2026, onder voorwaarden.
            """, subject: "Polis succesvol afgesloten - print je bewijs", sender: "Dekking Direct <polissen@dekkingdirect.example>")
        ]
        for doc in mails {
            #expect(MailExtraction.statesSettledPurchase(doc) && !MailExtraction.isPromotion(doc), "\(doc.subject)")
            if case .other = MailExtraction.gate(doc) { Issue.record("gated: \(doc.subject)") }
            for kind in [MailEvidence.Kind.charge, .upcomingCharge, .other, .started] {
                for amount in [nil, "6 €", "£6"] as [String?] {
                    let found = MailExtraction.verify([event(brand(doc), kind, amount: amount, cycle: .monthly)], in: doc).first
                    #expect([.charge, .started].contains(found?.kind ?? .other) && found?.amount == nil && found?.statedCycle == nil &&
                            found?.merchant.name == brand(doc), "\(doc.subject) \(kind) \(amount ?? "nil") → \(String(describing: found?.kind))")
                }
            }
            #expect([.charge, .started].contains(MailExtraction.fallback(for: doc).first?.kind ?? .other), "\(doc.subject) fallback")
        }
    }

    @Test func aLifecycleStatementNeedsTheReaderAsItsParty() {
        let mails = [
            document("""
            Bonjour,
            au sommaire :
            • La ville résilie son contrat avec l'opérateur de bus
            • Enquête★ : article payant, en accès libre pour nos abonnés
            • Culture : les sorties de la semaine
            Bonne lecture.
            Vous recevez cette lettre car vous êtes abonné au Carnet. Se désabonner
            """, subject: "Le Rendez-vous du jeudi : la ville résilie son contrat avec l'opérateur", sender: "Le Rendez-vous <lettre@lerendezvous.example>"),
            document("""
            Ciao,
            in questo numero:
            • Il comune disdice il contratto con il gestore dei rifiuti
            • Inchiesta★: articolo a pagamento, gratis per i nostri abbonati
            Buona lettura.
            Ricevi questa newsletter perché sei iscritto al Foglio. Disiscriviti
            """, subject: "Il Foglio del giovedì: il comune disdice il contratto con il gestore", sender: "Il Foglio <lettera@ilfoglio.example>"),
            document("""
            Hallo,
            heute im Überblick:
            • Die Stadt kündigt den Vertrag mit dem Busbetreiber
            • Recherche★: Bezahlartikel, frei für unsere Abonnenten
            Viel Spaß beim Lesen.
            Sie erhalten diesen Newsletter, weil Sie Abonnent des Blatts sind. Abmelden
            """, subject: "Das Blatt am Donnerstag: Stadt kündigt Vertrag mit Busbetreiber", sender: "Das Blatt <brief@dasblatt.example>"),
            document("""
            Hi,
            in this issue:
            • Airline cancels its contract with the airport operator
            • Investigation★: paid article, free for our subscribers
            Enjoy reading.
            You're getting this because you're subscribed to The Ledger. Unsubscribe
            """, subject: "The Ledger Thursday: airline cancels its contract with the airport", sender: "The Ledger <letter@theledger.example>")
        ]
        for doc in mails {
            #expect(!MailExtraction.statesOwnLifecycle(doc), "\(doc.subject)")
            for kind in [MailEvidence.Kind.cancelled, .ended, .started] {
                let found = MailExtraction.evidence(for: doc, proposed: [event(brand(doc), kind, product: "article payant")])
                #expect(found.allSatisfy { $0.kind == .other }, "\(doc.subject) \(kind)")
            }
            #expect(MailExtraction.fallback(for: doc).allSatisfy { $0.kind == .other }, "\(doc.subject) fallback")
        }
        // The reader as the party, in the subject or the body, still counts.
        let own = [
            document("Bonjour Paul, nous confirmons la résiliation. Accès jusqu'au 31 mars 2026.", subject: "Votre abonnement a été résilié",
                     sender: "Le Rendez-vous <abonnements@lerendezvous.example>"),
            document("Hallo Jan, Sie haben Ihr Abo gekündigt. Zugang bis 31.03.2026.", subject: "Kündigungsbestätigung",
                     sender: "Das Blatt <abo@dasblatt.example>"),
            document("Ciao Anna, hai disdetto il tuo abbonamento. Potrai leggere fino al 31 marzo 2026.", subject: "Abbonamento disdetto",
                     sender: "Il Foglio <abbonamenti@ilfoglio.example>")
        ]
        for doc in own {
            #expect(MailExtraction.evidence(for: doc, proposed: [event(brand(doc), .cancelled)]).first?.kind == .cancelled, "\(doc.subject)")
        }
    }

    @Test func aDiscountOfferedOnAConditionIsAnOfferInAnyLanguage() {
        let offers = [
            document("Für Sie als Kunde: 15 Euro Rabatt pro Monat auf die Grundgebühr, wenn Sie jetzt Festnetz dazubuchen.\nJetzt Angebot sichern\nAbmelden",
                     subject: "15 € Rabatt jeden Monat auf Ihre Rechnung!", sender: "Funkwelle <newsletter@nl.funkwelle.example>"),
            document("As a customer: £15 off every month on your line rental if you add home broadband today.\nGet the deal\nUnsubscribe",
                     subject: "£15 off your bill every month!", sender: "Linkline <news@linkline.example>"),
            document("Pour vous, client : 15 € de remise par mois sur votre forfait en ajoutant la fibre dès maintenant.\nJ'en profite\nSe désabonner",
                     subject: "15 € de remise chaque mois sur votre facture !", sender: "Onde Vive <infos@ondevive.example>"),
            document("Para ti, cliente: 15 € de descuento al mes en tu cuota si añades la fibra ahora.\nConsigue la oferta\nDarse de baja",
                     subject: "¡15 € de descuento cada mes en tu factura!", sender: "Señal Clara <noticias@senalclara.example>"),
            document("Voor jou als klant: € 15 korting per maand op je abonnement als je nu vast internet toevoegt.\nPak de deal\nAfmelden",
                     subject: "€ 15 korting per maand op je rekening!", sender: "Bereik <nieuwsbrief@bereik.example>"),
            document("Per te che sei cliente: 15 € di sconto al mese sul canone se aggiungi la fibra adesso.\nAttiva ora\nDisiscriviti",
                     subject: "15 € di sconto ogni mese sulla bolletta!", sender: "Onda Uno <comunicazioni@ondauno.example>")
        ]
        for doc in offers {
            #expect(MailExtraction.isPromotion(doc), "\(doc.subject)")
            if case .model = MailExtraction.gate(doc) {} else if case .receipt = MailExtraction.gate(doc) { Issue.record("receipt: \(doc.subject)") }
            for kind in [MailEvidence.Kind.upcomingCharge, .charge, .priceChange] {
                for amount in ["15 €", nil] as [String?] {
                    #expect(MailExtraction.evidence(for: doc, proposed: [event(brand(doc), kind, amount: amount, cycle: .monthly)])
                        .allSatisfy { $0.kind == .other && $0.amount == nil }, "\(doc.subject) \(kind)")
                }
            }
        }
        // A bill that applies a discount it already granted is still a bill.
        let bill = document("Rechnung Nr. R-2026-0991\nGrundgebühr 39,99 €\nRabatt -15,00 €\nRechnungsbetrag: 24,99 €, fällig am 15.03.2026",
                            subject: "Ihre Rechnung Nr. R-2026-0991", sender: "Funkwelle <rechnung@funkwelle.example>")
        #expect(!MailExtraction.isPromotion(bill))
        #expect(MailExtraction.verify([event("Funkwelle", .upcomingCharge, amount: "24,99 €")], in: bill).first?.kind == .upcomingCharge)
    }

    // MARK: Round 9c: account mails that also offer a discount

    @Test func anOwnAccountEventOutweighsAnOfferedDiscount() {
        // A cancellation with a win-back offer and a button stays the reader's cancellation.
        let cancellations = [
            document("Hi Robin,\nwe've cancelled your Lumafilm Plus membership as requested. You can keep watching until 30 April 2026.\nMiss us already? Come back and save 40% for two months.\nRestart now",
                     subject: "Your Lumafilm membership has been cancelled", sender: "Lumafilm <info@lumafilm.example>"),
            document("Hallo Jonas,\nwir haben Ihr Kinoblick-Abo gekündigt. Sie können es noch bis zum 30.04.2026 nutzen.\nDoch nicht? Kommen Sie zurück: 25 % Rabatt für drei Monate.\nJetzt reaktivieren",
                     subject: "Ihre Kündigung ist bestätigt", sender: "Kinoblick <info@kinoblick.example>")
        ]
        for doc in cancellations {
            #expect(!MailExtraction.isPromotion(doc), "\(doc.subject)")
            #expect(MailExtraction.verify([event(brand(doc), .cancelled, ends: "2026-04-30")], in: doc).first?.kind == .cancelled, "\(doc.subject)")
        }
        // A renewal whose price already includes a loyalty discount.
        let renewals = [
            (document("Hi Kim,\nyour Paginaro Pro annual plan renews on 2 May 2026 for €59.00. Your 15% loyalty discount is included.\nWe'll charge your card ending 1188.\nManage plan now",
                      subject: "Your Paginaro Pro plan renews on 2 May 2026", sender: "Paginaro <info@paginaro.example>"), "€59.00"),
            (document("Ciao Elena,\nil tuo piano annuale Notiva Pro si rinnova il 2 maggio 2026 a 59,00 €. Lo sconto fedeltà del 15% è già incluso.\nAddebiteremo la tua carta che termina con 1188.\nGestisci ora il piano",
                      subject: "Il tuo piano Notiva Pro si rinnova il 2 maggio", sender: "Notiva <comunicazioni@notiva.example>"), "59,00 €")
        ]
        for (doc, amount) in renewals {
            #expect(!MailExtraction.isPromotion(doc), "\(doc.subject)")
            let found = MailExtraction.verify([event(brand(doc), .upcomingCharge, amount: amount, cycle: .yearly, next: "2026-05-02")], in: doc).first
            #expect(found?.kind == .upcomingCharge, "\(doc.subject)")
            #expect(found?.amount == 59, "\(doc.subject)")
        }
        // A bill whose discount is one of its own lines.
        let bills = [
            (document("Hello,\nyour bill for April is ready.\nPlan Fibre 500 £40.00\nLoyalty discount -£4.00\nTotal due £36.00\nWe'll collect it by Direct Debit on 20 April 2026.\nView bill now",
                      subject: "Your April bill is ready", sender: "Telvio <billing@telvio.example>"), "£36.00"),
            (document("Bonjour,\nvotre facture d'avril est disponible.\nForfait Fibre 500 40,00 €\nRemise fidélité -4,00 €\nMontant à payer 36,00 €\nIl sera prélevé le 20 avril 2026.\nVoir ma facture maintenant",
                      subject: "Votre facture d'avril est disponible", sender: "Fibrelia <info@fibrelia.example>"), "36,00 €")
        ]
        for (doc, amount) in bills {
            #expect(!MailExtraction.isPromotion(doc), "\(doc.subject)")
            let found = MailExtraction.verify([event(brand(doc), .upcomingCharge, amount: amount)], in: doc).first
            #expect(found?.kind == .upcomingCharge, "\(doc.subject)")
            #expect(found?.amount == 36, "\(doc.subject)")
        }
        // A confirmed plan change whose new price includes a discount.
        let changes = [
            document("Guten Tag Frau Brandt,\nIhr Wechsel in den Tarif Netz M ist bestätigt. Ab dem 01.05.2026 zahlen Sie 12,00 € pro Monat (inkl. 3 € Rabatt).\nJetzt Mein Konto öffnen",
                     subject: "Ihr Tarifwechsel ist bestätigt", sender: "Netzwelle <info@netzwelle.example>"),
            document("Hola Pablo,\ntu cambio a la tarifa Red M está confirmado. Desde el 01/05/2026 pagarás 12,00 € al mes (descuento de 3 € incluido).\nAccede ahora a tu cuenta",
                     subject: "Tu cambio de tarifa está confirmado", sender: "Ondared <info@ondared.example>")
        ]
        for doc in changes {
            #expect(!MailExtraction.isPromotion(doc), "\(doc.subject)")
            let found = MailExtraction.verify([event(brand(doc), .charge, amount: "12,00 €", cycle: .monthly)], in: doc).first
            #expect(found.map { $0.kind != .other } == true, "\(doc.subject)")
            #expect(found?.amount == 12, "\(doc.subject)")
        }
        // A price change followed by a saving offer stays a price change.
        let prices = [
            document("Hi Jo,\nfrom 1 June 2026 your Sonora Premium subscription will cost €12.99 a month instead of €10.99.\nWant to save? Switch to the annual plan and get two months free.\nSwitch now",
                     subject: "An update to your Sonora Premium price", sender: "Sonora <news@sonora.example>"),
            document("Ciao Luca,\ndal 1 giugno 2026 il tuo abbonamento Melodia Premium costerà 12,99 € al mese invece di 10,99 €.\nVuoi risparmiare? Passa al piano annuale e hai due mesi gratis.\nPassa ora",
                     subject: "Aggiornamento del prezzo del tuo abbonamento", sender: "Melodia <news@melodia.example>")
        ]
        for doc in prices {
            #expect(!MailExtraction.isPromotion(doc), "\(doc.subject)")
            #expect(MailExtraction.verify([event(brand(doc), .priceChange, amount: "12,99", currency: "EUR", cycle: .monthly)], in: doc).first?.kind == .priceChange, "\(doc.subject)")
        }
        // Offers stay offers whatever the sender: a discount on a condition, with nothing of the reader's account.
        let offers = [
            document("Gentile cliente,\nper te 8 euro di sconto al mese sulla bolletta se aggiungi la linea mobile.\nScopri l'offerta",
                     subject: "Per te 8 € di sconto al mese", sender: "Fibrelia <servizioclienti@fibrelia.example>"),
            document("Hola,\nconsigue 1 TB por 4,99 € al mes en lugar de 6,99 € si te pasas al plan anual.\nAprovecha ahora",
                     subject: "Pásate a 1 TB y ahorra un 30 %", sender: "Nubeta <info@nubeta.example>")
        ]
        for doc in offers {
            #expect(MailExtraction.isPromotion(doc) || MailExtraction.verify([event(brand(doc), .upcomingCharge, amount: "4,99 €")], in: doc).first?.kind == .other, "\(doc.subject)")
        }
        // "info@" or "comunicazioni@" alone is a service address, not a mailing one; a mailing subdomain is.
        let service = document("Gentile cliente,\nla tua bolletta n. FB-2026-0441 è disponibile.\nImporto da pagare 31,00 €, scadenza 20/04/2026.",
                               subject: "Bolletta n. FB-2026-0441", sender: "Fibrelia <comunicazioni@fibrelia.example>")
        #expect(!MailExtraction.isPromotion(service))
    }

    @Test func aPurchaseThatWentThroughIsSettledInEveryLanguage() {
        let mails = [
            document("Gentile Marta,\ngrazie per aver scelto Domora. L'acquisto della polizza Casa n. DM-55120 è andato a buon fine: la copertura decorre dal 10/04/2026.\n\nProteggi anche la tua auto da 9 € al mese\nFai un preventivo",
                     subject: "Acquisto completato: la tua polizza Casa", sender: "Domora <polizze@domora.example>"),
            document("Hi Chris,\nyour purchase of the Harbourly Home cover went through: you're covered from 10 April 2026.\n\nInsure your pet too from £4 a month\nGet a quote",
                     subject: "Purchase complete: your home cover", sender: "Harbourly <policies@harbourly.example>"),
            document("Hola Inés,\ntu compra del seguro Hogar de Resguarda se ha completado correctamente. La cobertura empieza el 10/04/2026.\n\nProtege también tu coche desde 7 € al mes\nPide presupuesto",
                     subject: "Compra completada: tu seguro Hogar", sender: "Resguarda <polizas@resguarda.example>")
        ]
        for doc in mails {
            #expect(MailExtraction.statesSettledPurchase(doc), "\(doc.subject)")
            #expect(MailExtraction.verify([event(brand(doc), .other)], in: doc).first?.kind == .charge, "\(doc.subject)")
        }
    }

    @Test func aFailedChargeStatedInTheBodyIsAFailure() {
        let mails = [
            (document("Hola Marta,\nno hemos podido cobrar los 2,99 € de tu suscripción Nubeta 100 GB.\nActualiza tu método de pago.\nActualizar ahora",
                      subject: "Problema con tu suscripción Nubeta", sender: "Nubeta <info@nubeta.example>"), "2,99 €"),
            (document("Ciao Marco,\nnon siamo riusciti ad addebitare i 4,99 € del tuo abbonamento Cloudia 200 GB.\nAggiorna il metodo di pagamento.\nAggiorna ora",
                      subject: "Problema con il tuo abbonamento Cloudia", sender: "Cloudia <info@cloudia.example>"), "4,99 €"),
            (document("Hi Sam,\nwe couldn't charge your card for your Boxley 1 TB subscription (€3.99).\nPlease update your payment method.\nUpdate now",
                      subject: "Action needed on your Boxley subscription", sender: "Boxley <info@boxley.example>"), "€3.99")
        ]
        for (doc, amount) in mails {
            #expect(MailExtraction.verify([event(brand(doc), .upcomingCharge, amount: amount)], in: doc).first?.kind == .paymentFailed, "\(doc.subject)")
        }
    }

    @Test func aTrialEndingOnADateThenAPriceIsTheFirstChargeToCome() {
        let mails = [
            document("Bonjour Léa,\nvotre essai gratuit Cinéflux se termine le 5 avril 2026. Votre abonnement passera ensuite à 9,99 € par mois.\nÉconomisez avec l'offre annuelle : 20 % de remise.\nJ'en profite maintenant",
                     subject: "Votre essai gratuit se termine le 5 avril", sender: "Cinéflux <info@cineflux.example>"),
            document("Hi Alex,\nyour free Readora trial ends on 5 April 2026. Your subscription then continues at €9.99 a month.\nSave 20% with the annual plan.\nUpgrade now",
                     subject: "Your free trial ends on 5 April", sender: "Readora <info@readora.example>")
        ]
        for doc in mails {
            #expect(!MailExtraction.isPromotion(doc), "\(doc.subject)")
            for kind in [MailEvidence.Kind.started, .upcomingCharge] {
                let found = MailExtraction.verify([event(brand(doc), kind, amount: "9,99 €", cycle: .monthly)], in: doc).first
                #expect(found?.kind == .upcomingCharge, "\(doc.subject) \(kind)")
                #expect(found?.amount == 9.99, "\(doc.subject) \(kind)")
                #expect(found?.nextChargeDate != nil, "\(doc.subject) \(kind)")
            }
        }
    }

    @Test func aRenewalForAYearAndAMonthlyPassStateTheirCycle() {
        #expect(MailExtraction.cycleCues(in: "je abonnement is verlengd voor een jaar") == [.yearly])
        #expect(MailExtraction.cycleCues(in: "Lesewelt Plus Monatsabo 14,99 €") == [.monthly])
        #expect(MailExtraction.cycleCues(in: "Ihr Jahresabo Kinoblick 99,00 €") == [.yearly])
    }

    // MARK: Round 10: requests that are not payments, payments without an amount

    @Test func aRequestToDoSomethingOtherThanPayIsNotABillingEvent() {
        let requests = [
            document("Gentile Mario Rossi,\nCodice cliente: 123456789\nPDR: 00881234567890\nFornitura: Gas - Via Roma 1, Milano\nPeriodo utile per l'autolettura: dal 4 al 6 marzo 2026\nComunicando l'autolettura riceverai una bolletta basata sui consumi effettivi.\nComunica l'autolettura",
                     subject: "Comunica l'autolettura Gas della tua fornitura: è semplice e conviene", sender: "Energia Viva <noreply@energiaviva.example>"),
            document("Dear customer,\nAccount number: 5512-8890\nIt's time to send us your gas meter reading. You can submit it between 4 and 6 March 2026 in your account.\nA reading means your next bill is based on what you actually used.\nSubmit reading",
                     subject: "Send us your gas meter reading", sender: "Brightwatt <hello@brightwatt.example>"),
            document("Bonjour,\nNuméro client : 4471209\nTransmettez votre relevé de compteur d'électricité entre le 4 et le 6 mars 2026 depuis votre espace client.\nVotre facture sera ainsi calculée sur votre consommation réelle.\nJe transmets mon relevé",
                     subject: "C'est le moment de votre auto-relève", sender: "Voltéa <contact@voltea.example>"),
            document("Guten Tag Herr Weber,\nKundennummer: 7781203\nbitte teilen Sie uns Ihren Zählerstand für Gas bis zum 06.03.2026 mit.\nSo erhalten Sie eine Abrechnung nach Ihrem tatsächlichen Verbrauch.\nZählerstand melden",
                     subject: "Ihr Zählerstand für Gas", sender: "Stadtwärme <service@stadtwaerme.example>"),
            document("Hola Lucía,\nNúmero de cliente: 2290341\nEnvíanos la lectura del contador de gas entre el 4 y el 6 de marzo de 2026.\nAsí tu factura reflejará tu consumo real.\nEnviar lectura",
                     subject: "Envíanos tu lectura del contador", sender: "Gasnova <clientes@gasnova.example>"),
            document("Beste klant,\nKlantnummer: 88120044\nGeef je meterstand voor gas door tussen 4 en 6 maart 2026.\nZo baseren we je jaarafrekening op je echte verbruik.\nMeterstand doorgeven",
                     subject: "Geef je meterstand door", sender: "Energiek <klantenservice@energiek.example>"),
            document("Hi Sam,\nCustomer number: 66120\nplease update your contact details before 10 March 2026 so we can reach you about your plan.\nUpdate details",
                     subject: "Please update your details", sender: "Telvio <care@telvio.example>")
        ]
        for doc in requests {
            #expect(MailExtraction.requestsNonPaymentAction(doc), "\(doc.subject)")
            for proposal in [event(brand(doc), .upcomingCharge, next: "2026-03-06"), event(brand(doc), .charge)] {
                let found = MailExtraction.evidence(for: doc, proposed: [proposal])
                #expect(found.allSatisfy { $0.kind == .other && $0.nextChargeDate == nil }, "\(doc.subject)")
            }
            #expect(MailExtraction.fallback(for: doc).allSatisfy { $0.kind == .other }, "\(doc.subject)")
        }
        // A bill that also mentions the reading keeps its amount and date.
        let bills = [
            (document("Hello,\nyour bill is ready: 48.00 EUR, we will collect it on 12 March 2026.\nRemember you can also send your meter reading in the app.",
                      subject: "Your bill is ready", sender: "Brightwatt <billing@brightwatt.example>"), "48.00 EUR"),
            (document("Gentile cliente,\nla bolletta di febbraio è disponibile: importo 48,00 €, addebito il 12/03/2026.\nRicorda che puoi comunicare l'autolettura dall'app.",
                      subject: "La tua bolletta è disponibile", sender: "Energia Viva <bollette@energiaviva.example>"), "48,00 €")
        ]
        for (doc, amount) in bills {
            #expect(!MailExtraction.requestsNonPaymentAction(doc), "\(doc.subject)")
            let found = MailExtraction.evidence(for: doc, proposed: [event(brand(doc), .upcomingCharge, amount: amount)]).first
            #expect(found?.kind == .upcomingCharge, "\(doc.subject)")
            #expect(found?.amount == 48, "\(doc.subject)")
            #expect(found?.nextChargeDate != nil, "\(doc.subject)")
        }
    }

    @Test func aCompletedPaymentWithoutAnAmountIsACharge() {
        let payments = [
            document("Bonjour Camille,\nVotre paiement a bien été effectué !\nMerci de votre confiance et à bientôt au club.\nL'équipe Forme Plus",
                     subject: "Votre paiement a bien été effectué !", sender: "Forme Plus <club@formeplus.example>"),
            document("Ciao Giulia,\nil tuo pagamento è andato a buon fine.\nTi aspettiamo in palestra!",
                     subject: "Pagamento andato a buon fine", sender: "Palestra Arca <info@palestraarca.example>"),
            document("Hi Tom,\nthanks, your payment was successful.\nSee you at the studio.",
                     subject: "Payment successful", sender: "Corestudio <hello@corestudio.example>"),
            document("Hallo Lena,\nIhre Zahlung ist bei uns eingegangen.\nBis bald im Studio!",
                     subject: "Zahlung eingegangen", sender: "Kraftwerk Fit <info@kraftwerkfit.example>"),
            document("Hola Pedro,\ntu pago se ha realizado correctamente.\n¡Nos vemos en el club!",
                     subject: "Tu pago se ha realizado", sender: "Club Brío <hola@clubbrio.example>"),
            document("Hoi Daan,\nje betaling is geslaagd.\nTot snel in de sportschool!",
                     subject: "Je betaling is geslaagd", sender: "Sportlab <info@sportlab.example>")
        ]
        for doc in payments {
            #expect(MailExtraction.statesCompletedOwnPayment(doc), "\(doc.subject)")
            if case .receipt(let found) = MailExtraction.gate(doc) {
                #expect(found.count == 1 && found[0].kind == .charge && found[0].amount == nil && found[0].date == doc.date, "\(doc.subject)")
            } else {
                Issue.record("\(doc.subject): not settled at the gate")
            }
            #expect(MailExtraction.evidence(for: doc, proposed: [event(brand(doc), .other)]).first?.kind == .charge, "\(doc.subject)")
        }
        // Near misses keep what they are: a payment-method update, a failure, a refund, a reminder of a payment due,
        // a payment not yet received, a payment to the reader.
        let others: [(MailExtraction.Document, MailEvidence.Kind?)] = [
            (document("Hi Tom,\nyour payment method was updated successfully.\nNo further action is needed.",
                      subject: "Payment method updated", sender: "Corestudio <hello@corestudio.example>"), nil),
            (document("Bonjour Camille,\nvotre moyen de paiement a bien été enregistré.",
                      subject: "Moyen de paiement enregistré", sender: "Forme Plus <club@formeplus.example>"), nil),
            (document("Ciao Giulia,\nil pagamento del tuo abbonamento non è andato a buon fine.\nAggiorna la carta.",
                      subject: "Pagamento non riuscito", sender: "Palestra Arca <info@palestraarca.example>"), .paymentFailed),
            (document("Hallo Lena,\nIhre Erstattung wurde bearbeitet. Die Zahlung ist eingegangen.",
                      subject: "Ihre Erstattung", sender: "Kraftwerk Fit <info@kraftwerkfit.example>"), .refund),
            (document("Hola Pedro,\nte recordamos que el pago de tu cuota vence el 10 de marzo.\nGracias.",
                      subject: "Recordatorio de pago", sender: "Club Brío <hola@clubbrio.example>"), nil),
            (document("Hoi Daan,\nwe hebben je betaling nog niet ontvangen.\nBetaal binnen 7 dagen.",
                      subject: "Betaling nog niet ontvangen", sender: "Sportlab <info@sportlab.example>"), nil)
        ]
        for (doc, kind) in others {
            #expect(!MailExtraction.statesCompletedOwnPayment(doc), "\(doc.subject)")
            if let kind { #expect(MailExtraction.fallback(for: doc).first?.kind == kind, "\(doc.subject)") }
            else { #expect(MailExtraction.fallback(for: doc).allSatisfy { $0.kind != .charge }, "\(doc.subject)") }
        }
    }

    // MARK: Round 10b: whose payment, amountless events, a debit still to come

    @Test func aPaymentConfirmationIsTheReadersOwnPayment() {
        let others = [
            document("Good news,\nthe buyer's payment for your listing 'Oak desk' has been received. Please ship the item within 3 days.",
                     subject: "A buyer's payment has been received", sender: "Marketlane <notify@marketlane.example>"),
            document("Buone notizie,\nil pagamento dell'acquirente per il tuo annuncio 'Scrivania' è stato ricevuto. Spedisci l'articolo entro 3 giorni.",
                     subject: "Il pagamento dell'acquirente è stato ricevuto", sender: "Mercatino <avvisi@mercatino.example>"),
            document("Bonne nouvelle,\nle paiement de votre client a bien été reçu. Expédiez la commande sous 3 jours.",
                     subject: "Paiement du client reçu", sender: "Vendéo <notif@vendeo.example>"),
            document("Hallo,\ndie Zahlung von Ihrem Mieter ist eingegangen.",
                     subject: "Zahlung von Mieter eingegangen", sender: "Hausnetz <info@hausnetz.example>"),
            document("Hola,\nhas recibido un pago: el pago del comprador se ha recibido.",
                     subject: "Has recibido un pago", sender: "Rastrillo <avisos@rastrillo.example>"),
            document("Hoi,\nje hebt een betaling ontvangen. De betaling van de koper is ontvangen.",
                     subject: "Betaling van koper ontvangen", sender: "Tweedekans <info@tweedekans.example>")
        ]
        for doc in others {
            #expect(!MailExtraction.statesCompletedOwnPayment(doc), "\(doc.subject)")
            #expect(MailExtraction.fallback(for: doc).allSatisfy { $0.kind != .charge }, "\(doc.subject)")
        }
        // The reader's own payment stays one, with a possessive, a bare "payment received" or "we've received your payment".
        let own = [
            document("Hello Ana,\nwe've received your payment. See you at the studio.", subject: "Thanks", sender: "Corestudio <hello@corestudio.example>"),
            document("Bonjour,\nmerci, le paiement a bien été reçu.", subject: "Paiement reçu", sender: "Forme Plus <club@formeplus.example>"),
            document("Hola,\ntu pago mensual se ha recibido correctamente.", subject: "Pago recibido", sender: "Club Brío <hola@clubbrio.example>")
        ]
        for doc in own { #expect(MailExtraction.statesCompletedOwnPayment(doc), "\(doc.subject)") }
    }

    @Test func anAmountlessFailedPaymentOrRefundIsStillThatEvent() {
        let failed = [
            document("Ciao Luca,\nil tuo pagamento non è andato a buon fine. Aggiorna il metodo di pagamento per non perdere l'accesso.\nAggiorna ora",
                     subject: "Il pagamento non è andato a buon fine", sender: "Palestra Vivo <noreply@palestravivo.example>"),
            document("Hi Sam,\nyour payment failed. Update your card to keep your access to the gym.\nUpdate now",
                     subject: "Your payment failed", sender: "Pulsegym <noreply@pulsegym.example>"),
            document("Bonjour Léo,\nvotre paiement a échoué. Mettez à jour votre carte pour conserver votre accès.",
                     subject: "Votre paiement a échoué", sender: "Salle Nova <noreply@sallenova.example>"),
            document("Hallo Jan,\nIhre Zahlung ist fehlgeschlagen. Aktualisieren Sie Ihre Karte, damit Ihr Zugang nicht gesperrt wird.",
                     subject: "Zahlung fehlgeschlagen", sender: "Fitwerk <noreply@fitwerk.example>")
        ]
        for doc in failed {
            #expect(MailExtraction.failedPaymentIsRecurring(doc), "\(doc.subject)")
            #expect(MailExtraction.evidence(for: doc, proposed: [event(brand(doc), .paymentFailed)]).first?.kind == .paymentFailed, "\(doc.subject)")
            let fallback = MailExtraction.fallback(for: doc).first
            #expect(fallback?.kind == .paymentFailed && fallback?.amount == nil, "\(doc.subject)")
        }
        // A failed payment for a one-off order stays an order matter.
        let order = document("Hi,\nthe payment for your order #55120 failed. Your order has been cancelled.", subject: "Payment failed for order #55120",
                             sender: "Bigshop <orders@bigshop.example>")
        #expect(MailExtraction.evidence(for: order, proposed: [event("Bigshop", .paymentFailed)]).first?.kind == .other)
        // A refund notice with no amount is still a refund; a cancellation with no amount still a cancellation.
        let refund = document("Hi Sam,\nyour refund for the Pulsegym membership has been processed.", subject: "Your refund has been processed",
                              sender: "Pulsegym <noreply@pulsegym.example>")
        #expect(MailExtraction.fallback(for: refund).first?.kind == .refund)
        let cancelled = document("Hi Sam,\nyour Pulsegym membership has been cancelled.", subject: "Your membership has been cancelled",
                                 sender: "Pulsegym <noreply@pulsegym.example>")
        #expect(MailExtraction.fallback(for: cancelled).first?.kind == .cancelled)
    }

    @Test func aDebitDateAfterTheMailIsAChargeToCome() {
        let date = ISO8601DateFormatter().date(from: "2026-12-02T09:00:00Z")!
        func mail(_ body: String, _ subject: String, _ sender: String) -> MailExtraction.Document {
            MailExtraction.Document(BillingMessage(subject: subject, sender: sender, body: body, source: ""), date: date, messageID: "d")
        }
        let toCome = [
            (mail("Gentile Marta,\nla bolletta gas di novembre è disponibile. Importo: 61,20 €. Addebito sul tuo conto il 15 dicembre 2026.\nRicorda che puoi sempre comunicare l'autolettura.\nVedi bolletta",
                  "La tua bolletta gas è disponibile", "Solterra Luce <servizi@solterra.example>"), "61,20 €"),
            (mail("Bonjour,\nvotre facture de novembre est disponible. Montant : 61,20 €. Prélèvement le 15 décembre 2026.",
                  "Votre facture est disponible", "Clairgaz <factures@clairgaz.example>"), "61,20 €"),
            (mail("Guten Tag,\nIhre Rechnung für November ist da. Betrag: 61,20 €. Abbuchung am 15.12.2026.",
                  "Ihre Rechnung ist da", "Stadtgas <rechnung@stadtgas.example>"), "61,20 €"),
            (mail("Beste klant,\nje factuur van november staat klaar. Bedrag: € 61,20. Afschrijving op 15 december 2026.",
                  "Je factuur staat klaar", "Gaswijk <factuur@gaswijk.example>"), "€ 61,20")
        ]
        for (doc, amount) in toCome {
            let found = MailExtraction.verify([event(brand(doc), .charge, amount: amount, next: "2026-12-15")], in: doc).first
            #expect(found?.kind == .upcomingCharge, "\(doc.subject)")
            #expect(found?.amount == 61.2, "\(doc.subject)")
            #expect(found?.nextChargeDate != nil, "\(doc.subject)")
        }
        // A debit on or before the mail's date, or a receipt that names the next renewal, stays a charge.
        let done = [
            (mail("Gentile Marta,\nla bolletta di novembre è disponibile. Importo: 61,20 €. Addebito sul tuo conto il 1 dicembre 2026.",
                  "La tua bolletta gas è disponibile", "Solterra Luce <servizi@solterra.example>"), "61,20 €"),
            (mail("Hi Sam,\nthanks for your payment. Amount paid: €61.20.\nNext payment on 2 January 2027.",
                  "Your receipt", "Pulsegym <billing@pulsegym.example>"), "€61.20"),
            (mail("Hallo,\nvielen Dank für Ihre Zahlung von 61,20 €. Die nächste Abbuchung erfolgt am 02.01.2027.",
                  "Ihre Zahlungsbestätigung", "Fitwerk <billing@fitwerk.example>"), "61,20 €")
        ]
        for (doc, amount) in done {
            #expect(MailExtraction.verify([event(brand(doc), .charge, amount: amount)], in: doc).first?.kind == .charge, "\(doc.subject)")
        }
    }

    @Test func accuracyAndHtmlEntityImprovements() async throws {
        // Full HTML named, decimal and hex entity decoding.
        #expect(MailHTML.decodeEntities("Abbonamento &egrave; attivo &ndash; &#8364;9,99 &#x20AC;10 &copy; 2026") ==
                "Abbonamento è attivo – €9,99 €10 © 2026")

        // A completed payment confirmation with a long body and unsubscribe footer is never editorial.
        let paymentWithFooter = document("""
        Bonjour Camille,
        Votre paiement a bien été effectué !
        Merci de votre confiance, votre accès au club reste ouvert cette semaine.
        Consultez les horaires de votre club sur votre espace membre dès maintenant.
        Découvrez nos nouveaux cours collectifs disponibles dans tous les clubs.
        Pensez à apporter votre serviette et votre cadenas à chaque séance.
        Besoin d'aide ? Notre équipe support répond sept jours sur sept en ligne.
        Vous pouvez gérer vos préférences de communication dans votre profil.
        Retrouvez l'application mobile pour suivre vos entraînements quotidiens.
        Merci encore pour votre fidélité auprès de toute notre équipe au club.
        Se désabonner | Politique de confidentialité
        """, subject: "Votre paiement a bien été effectué !", sender: "Forme Plus <club@formeplus.example>")
        #expect(!MailExtraction.isEditorial(paymentWithFooter))
        if case .receipt(let settled) = MailExtraction.gate(paymentWithFooter) {
            #expect(settled.first?.kind == .charge)
        } else {
            Issue.record("Expected payment confirmation with footer to settle as charge")
        }

        // General T&C and fee-schedule updates are not personal subscription price changes.
        let tcs = document("We are updating your trading service fee schedule from 1 May 2026. Review the updated T&Cs in the app.",
                           subject: "Important updates to our Trading T&Cs and fees", sender: "Tradebank <no-reply@tradebank.example>")
        #expect(MailExtraction.verify([event("Tradebank", .priceChange, amount: "€5.00")], in: tcs).first?.kind == .other)

        // Late-payment penalties are filtered, while a utility bill with a conditional late-fee clause stays intact.
        let penalty = document("Gentile studente,\nè stato emesso un addebito aggiuntivo di 10,00 € per mancato pagamento della contribuzione entro la scadenza.",
                               subject: "Addebito aggiuntivo per ritardato pagamento", sender: "Ateneo <segreteria@ateneo.example>")
        #expect(MailExtraction.isPenaltyOrFine(penalty))
        #expect(MailExtraction.verify([event("Ateneo", .upcomingCharge, amount: "10,00 €")], in: penalty).first?.kind == .other)

        let normalBill = document("La tua bolletta mensile è pronta.\nTotale da pagare: 42,00 €.\nScadenza: 15/12/2026.\nIn caso di ritardato pagamento potrebbero essere applicati interessi di mora.",
                                  subject: "La tua bolletta è disponibile", sender: "Lucevera <bollette@lucevera.example>")
        #expect(!MailExtraction.isPenaltyOrFine(normalBill))

        // Unbalanced quotes stripped without harming contractions.
        #expect(MailExtraction.productName("Dominio 'example.com'") == "Dominio example.com")
        #expect(MailExtraction.productName("L'abonnement Plus") == "L'abonnement Plus")

        // Plan duration without preposition and signed subscription contract.
        #expect(MailExtraction.cycleCues(in: "Abbonamento 1 MESE BRONZE") == [.monthly])
        let signed = document("Il documento è stato firmato correttamente.\nAbbonamento 1 MESE BRONZE — 39,90 € al mese.",
                              subject: "Il documento è stato firmato", sender: "Sportclub <info@sportclub.example>")
        #expect(MailExtraction.statesSignedContract(signed))
        #expect(MailExtraction.fallback(for: signed).first?.kind == .started)

        // Completion-pass sibling fast path reads a clean sibling without invoking the model.
        let template = MailEvidence(messageID: "m0", date: ExtractionFixture.messageDate, channel: .direct,
                                    merchant: MerchantResolver.identity(named: "Lumenbox", sender: "Lumenbox <billing@lumenbox.example>"),
                                    product: "Pro", kind: .charge, amount: Decimal(string: "9.99"), currency: "EUR", statedCycle: .monthly,
                                    subject: "Your Lumenbox receipt", sender: "Lumenbox <billing@lumenbox.example>")
        let sibling = BillingMessage(subject: "Your Lumenbox receipt #4412", sender: "Lumenbox <billing@lumenbox.example>",
                                     body: "Thank you for your payment.\nTotal paid: €9.99\nBilled monthly.", source: "")
        MailExtraction.resetStats()
        let extracted = try await MailExtraction.evidenceForSeriesSibling(in: sibling, date: ExtractionFixture.messageDate,
                                                                          messageID: "m1", template: template)
        #expect(extracted.count == 1 && extracted[0].kind == .charge && extracted[0].amount == Decimal(string: "9.99"))
        #expect(extracted[0].currency == "EUR" && extracted[0].statedCycle == .monthly)
        #expect(MailExtraction.stats.modelCalls == 0)

        // Win-back trial-reactivation promos and non-payment actions settle at the gate with zero model calls.
        let winback = document("Ciao Alex,\nriattiva il tuo periodo di prova Premium gratuito per 1 mese.\nAttiva ora",
                               subject: "Alex, riattiva il tuo periodo di prova Premium", sender: "CareerNet <news@em.careernet.example>")
        #expect(MailExtraction.isPromotion(winback))
        if case .other = MailExtraction.gate(winback) {} else { Issue.record("Expected win-back trial offer to settle as other") }

        let meter = document("Gentile cliente,\nCodice cliente: 123456\nComunica l'autolettura Gas della tua fornitura dal 4 al 6 marzo 2026.",
                             subject: "Comunica l'autolettura Gas della tua fornitura", sender: "Energia Viva <no-reply@energiaviva.example>")
        if case .other = MailExtraction.gate(meter) {} else { Issue.record("Expected meter reading to settle at deterministicNotice") }

        // Subject-level non-payment / tuition penalty settles at the gate even if enrollment words appear in the body.
        let tuitionPenalty = document("Gentile studente,\nper il mancato pagamento della rata dell'iscrizione annuale è stato applicato un addebito aggiuntivo di 10,00 €.",
                                      subject: "Mancato pagamento della contribuzione studentesca a.a. 2025/26", sender: "Ateneo <tasse@ateneo.example>")
        #expect(MailExtraction.isPenaltyOrFine(tuitionPenalty))
        if case .other = MailExtraction.gate(tuitionPenalty) {} else { Issue.record("Expected tuition penalty to settle at deterministicNotice") }
    }

    @Test func crlfHeadersAndAdjacentMonthDatesAndSiblingProductCheck() async throws {
        // CRLF raw source splits headers cleanly to extract To: recipient.
        let crlfMessage = BillingMessage(
            subject: "Receipt", sender: "Lumenbox <billing@lumenbox.example>", body: "Total: €9.99",
            source: "From: billing@lumenbox.example\r\nTo: alex@example.com\r\nSubject: Receipt\r\n\r\nTotal: €9.99"
        )
        let doc = MailExtraction.Document(crlfMessage, date: ExtractionFixture.messageDate, messageID: "crlf1")
        #expect(doc.recipient == "alex@example.com")

        // Date parser picks the day adjacent to the month name, not an unrelated earlier number ("in 7 days").
        let parsed = try #require(MailExtraction.parseDate("in 7 days on 24 November 2026", language: "en", monthFirst: false,
                                                           near: ExtractionFixture.messageDate, future: true))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let comps = utc.dateComponents([.year, .month, .day], from: parsed)
        #expect(comps.year == 2026 && comps.month == 11 && comps.day == 24)

        // Series sibling does not stamp an unmentioned template product onto a sibling that omits it.
        let template = MailEvidence(messageID: "t0", date: ExtractionFixture.messageDate, channel: .direct,
                                    merchant: MerchantResolver.identity(named: "Lumenbox", sender: "billing@lumenbox.example"),
                                    product: "Ultra Tier", kind: .charge, amount: Decimal(string: "9.99"), currency: "EUR", statedCycle: .monthly,
                                    subject: "Your Lumenbox receipt", sender: "Lumenbox <billing@lumenbox.example>")
        let sibling = BillingMessage(subject: "Your Lumenbox receipt #4413", sender: "Lumenbox <billing@lumenbox.example>",
                                     body: "Thank you for your payment.\nTotal paid: €9.99\nBilled monthly.", source: "")
        let extracted = try await MailExtraction.evidenceForSeriesSibling(in: sibling, date: ExtractionFixture.messageDate,
                                                                          messageID: "m2", template: template)
        #expect(extracted.count == 1 && extracted[0].product == nil)
    }

    @Test func gateRejectsFalsePositiveLifecycleWordsAndSiblingHandlesProcessorMultiAmountAndUnpriced() async throws {
        // Automated-email notice, privacy/return policy, "due to", billing address, and login failure do not trigger the LLM.
        let orderWithPolicies = document(
            "This is an automated email.\nBilling address: 12 Oak St\nTotal paid: €42.00\nSee our return policy and privacy policy. Delivery may delay due to weather.",
            subject: "Order confirmation #9921",
            sender: "BookShop <orders@bookshop.example>"
        )
        guard case .receipt(let foundOrder) = MailExtraction.gate(orderWithPolicies) else {
            Issue.record("Order with automated/policy/due-to wording should settle without the model"); return
        }
        #expect(foundOrder.first?.kind == .charge && foundOrder.first?.amount == 42)

        let securityAlert = document(
            "A sign-in attempt failed from a new browser. This is an automated security notification.",
            subject: "Security alert",
            sender: "Acme Cloud <security@acmecloud.example>"
        )
        guard case .other = MailExtraction.gate(securityAlert) else {
            Issue.record("Unpriced login-failed automated alert should settle as other"); return
        }

        // Sibling fast path: multi-amount invoice matching template.amount settles with 0 model calls.
        MailExtraction.resetStats()
        let directTemplate = MailEvidence(
            messageID: "t1", date: ExtractionFixture.messageDate, channel: .direct,
            merchant: MerchantResolver.identity(named: "CloudHost", sender: "billing@cloudhost.example"),
            kind: .charge, amount: Decimal(string: "19.99"), currency: "EUR", statedCycle: .monthly,
            subject: "Your CloudHost invoice", sender: "CloudHost <billing@cloudhost.example>"
        )
        let multiAmountSibling = BillingMessage(
            subject: "Your CloudHost invoice #5502", sender: "CloudHost <billing@cloudhost.example>",
            body: "Previous balance: €0.00\nUsage line: €16.39\nTotal paid: €19.99\nBilled monthly.",
            source: ""
        )
        let multi = try await MailExtraction.evidenceForSeriesSibling(in: multiAmountSibling, date: ExtractionFixture.messageDate,
                                                                      messageID: "m-multi", template: directTemplate)
        #expect(multi.count == 1 && multi[0].amount == Decimal(string: "19.99") && multi[0].currency == "EUR")

        // Sibling fast path: matching processor merchant settles with 0 model calls.
        let processorTemplate = MailEvidence(
            messageID: "t2", date: ExtractionFixture.messageDate, channel: .processor,
            merchant: MerchantResolver.identity(named: "Linear", sender: "invoice+statements@stripe.com"),
            kind: .charge, amount: Decimal(string: "10.00"), currency: "USD", statedCycle: .monthly,
            subject: "Your receipt from Linear", sender: "Stripe <invoice+statements@stripe.com>"
        )
        let processorSibling = BillingMessage(
            subject: "Your receipt from Linear #1082", sender: "Stripe <invoice+statements@stripe.com>",
            body: "Receipt from Linear\nTotal paid: $10.00\nBilled monthly.",
            source: ""
        )
        let proc = try await MailExtraction.evidenceForSeriesSibling(in: processorSibling, date: ExtractionFixture.messageDate,
                                                                     messageID: "m-proc", template: processorTemplate)
        #expect(proc.count == 1 && proc[0].merchant.name == "Linear" && proc[0].amount == 10 && proc[0].currency == "USD")

        // Sibling fast path: unpriced sibling in an unpriced series settles with 0 model calls.
        let unpricedTemplate = MailEvidence(
            messageID: "t3", date: ExtractionFixture.messageDate, channel: .direct,
            merchant: MerchantResolver.identity(named: "FiberTel", sender: "noreply@fibertel.example"),
            kind: .upcomingCharge, statedCycle: .monthly,
            subject: "Your FiberTel invoice is ready", sender: "FiberTel <noreply@fibertel.example>"
        )
        let unpricedSibling = BillingMessage(
            subject: "Your FiberTel invoice is ready", sender: "FiberTel <noreply@fibertel.example>",
            body: "Log in to your customer portal to view your latest bill.",
            source: ""
        )
        let unpriced = try await MailExtraction.evidenceForSeriesSibling(in: unpricedSibling, date: ExtractionFixture.messageDate,
                                                                         messageID: "m-unpriced", template: unpricedTemplate)
        #expect(unpriced.count == 1 && unpriced[0].kind == .upcomingCharge && unpriced[0].amount == nil)

        // Variable direct utility bill (3.5x seasonal swing on a single labelled total) settles without the LLM.
        let utilityTemplate = MailEvidence(
            messageID: "t4", date: ExtractionFixture.messageDate, channel: .direct,
            merchant: MerchantResolver.identity(named: "GasCo", sender: "bollette@gasco.example"),
            kind: .charge, amount: Decimal(string: "40.00"), currency: "EUR", statedCycle: .monthly,
            subject: "Bolletta GasCo", sender: "GasCo <bollette@gasco.example>"
        )
        let winterBill = BillingMessage(
            subject: "Bolletta GasCo Gennaio", sender: "GasCo <bollette@gasco.example>",
            body: "Gentile cliente,\nTotale pagato: €140.00\nFornitura gas mensile.",
            source: ""
        )
        let utility = try await MailExtraction.evidenceForSeriesSibling(in: winterBill, date: ExtractionFixture.messageDate,
                                                                        messageID: "m-util", template: utilityTemplate)
        #expect(utility.count == 1 && utility[0].amount == 140 && utility[0].currency == "EUR")

        // Unpriced non-billing notice with stray lifecycle words ("expires", "member", "plan") settles as `.other`.
        let otpNotice = document(
            "Hi member, your verification link expires in 15 minutes. Plan your visit anytime.",
            subject: "Verify your sign-in",
            sender: "Museum <noreply@museum.example>"
        )
        guard case .other = MailExtraction.gate(otpNotice) else {
            Issue.record("Unpriced verification link with stray lifecycle words should settle as other"); return
        }

        // One-off fast path: non-recurring receipt with cancellation policy and stale (>13m) monthly receipt settle with 0 model calls.
        let oneOffOrder = BillingMessage(
            subject: "Receipt #881", sender: "CraftStore <orders@craftstore.example>",
            body: "Thank you for your order.\nTotal paid: €55.00\nYou may cancel or request a refund within 14 days.",
            source: ""
        )
        let oneOffFound = try await MailExtraction.evidenceForOneOff(in: oneOffOrder, date: ExtractionFixture.messageDate,
                                                                     messageID: "oo1", asOf: ExtractionFixture.messageDate)
        #expect(oneOffFound.count == 1 && oneOffFound[0].kind == .charge && oneOffFound[0].amount == 55)

        let staleDate = ExtractionFixture.messageDate.addingTimeInterval(-450 * 86_400)
        let staleMonthly = BillingMessage(
            subject: "Your monthly receipt", sender: "OldApp <billing@oldapp.example>",
            body: "Total paid: €9.99 per month.",
            source: ""
        )
        let staleFound = try await MailExtraction.evidenceForOneOff(in: staleMonthly, date: staleDate,
                                                                    messageID: "oo2", asOf: ExtractionFixture.messageDate)
        #expect(staleFound.count == 1 && staleFound[0].amount == 9.99)
        #expect(MailExtraction.stats.modelCalls == 0)
    }
}
