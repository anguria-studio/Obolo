import Foundation
import OboloCore
import Testing

struct AppleReceiptTests {
    private let sampleDate = ISO8601DateFormatter().date(from: "2026-12-03T10:00:00Z")!

    private func parse(_ body: String, subject: String = "Your receipt from Apple.",
                       sender: String = "Apple <no_reply@email.apple.com>") -> [AppleReceipt] {
        AppleReceipt.parse(BillingMessage(subject: subject, sender: sender, body: body, source: ""), date: sampleDate)
    }

    @Test func parsesBundledMultiSubscriptionInvoiceAndSkipsOneTimeAppPurchase() throws {
        let body = """
        ORDER ID: ML8K49X2P1
        DOCUMENT NO.: 148201934120

        APP STORE
        iCloud+
        iCloud+ with 200 GB storage (Monthly)
        Renews January 3, 2027
        €2.99

        Sketchbook Pro
        In-App Purchase
        €4.99

        Bear - Markdown Notes
        Bear Pro (Yearly)
        In-App Purchase
        Renews December 3, 2027
        €29.99

        Subtotal €37.97
        TOTAL €37.97
        """
        let receipts = parse(body)
        #expect(receipts.count == 2)
        #expect(receipts[0].merchant == "iCloud+" && receipts[0].amount == Decimal(string: "2.99"))
        #expect(receipts[0].currency == "EUR" && receipts[0].cycle == .monthly && receipts[0].orderID == "ML8K49X2P1")
        #expect(receipts[0].renewalDate != nil)
        #expect(receipts[1].merchant == "Bear - Markdown Notes" && receipts[1].plan == "Bear Pro")
        #expect(receipts[1].amount == Decimal(string: "29.99") && receipts[1].cycle == .yearly)
    }

    @Test func parsesItalianFrenchAndGermanAppleReceipts() throws {
        let it = parse("""
        ID ORDINE: IT99281726
        Apple One
        Individuale (Mensile)
        Si rinnova il 3 gen 2027
        19,95 €
        Totale 19,95 €
        """, subject: "La tua ricevuta da Apple.")
        #expect(it.count == 1 && it[0].merchant == "Apple One" && it[0].amount == Decimal(string: "19.95"))
        #expect(it[0].currency == "EUR" && it[0].cycle == .monthly && it[0].orderID == "IT99281726")

        let fr = parse("""
        N° DE COMMANDE: FR44556677
        Apple Music
        Individuel (Mensuel)
        Renouvellement le 3 janv. 2027
        10,99 €
        Total 10,99 €
        """, subject: "Votre facture Apple")
        #expect(fr.count == 1 && fr[0].merchant == "Apple Music" && fr[0].amount == Decimal(string: "10.99"))
        #expect(fr[0].currency == "EUR" && fr[0].cycle == .monthly)

        let de = parse("""
        BESTELLNUMMER: DE11223344
        iCloud+
        iCloud+ mit 2 TB Speicher (Monatlich)
        Verlängert sich am 3. Januar 2027
        9,99 €
        Gesamt 9,99 €
        """, subject: "Ihre Rechnung von Apple.")
        #expect(de.count == 1 && de[0].merchant == "iCloud+" && de[0].amount == Decimal(string: "9.99"))
        #expect(de[0].currency == "EUR" && de[0].cycle == .monthly)
    }

    @Test func parsesCancellationAndBillingProblemAndSkipsNonBillingMail() async throws {
        let cancelled = parse("""
        Your subscription has been cancelled.
        Subscription: Strava
        Expires on: December 20, 2026
        """, subject: "Your subscription has been cancelled")
        #expect(cancelled.count == 1 && cancelled[0].kind == .cancelled && cancelled[0].merchant == "Strava")
        #expect(cancelled[0].amount == nil && cancelled[0].accessEndDate != nil)

        let failed = parse("""
        There is a billing problem with a previous purchase.
        Subscription: Apple TV+
        Price: €9.99/month
        """, subject: "Billing problem with your subscription")
        #expect(failed.count == 1 && failed[0].kind == .billingProblem && failed[0].merchant == "Apple TV+")
        #expect(failed[0].amount == Decimal(string: "9.99") && failed[0].currency == "EUR")

        // Security/marketing mail from Apple is excluded with zero LLM calls.
        MailExtraction.resetStats()
        let security = BillingMessage(subject: "Your Apple ID was used to sign in on a new Mac",
                                      sender: "Apple <no_reply@email.apple.com>",
                                      body: "If this was you, you can disregard this email.", source: "")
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
}
