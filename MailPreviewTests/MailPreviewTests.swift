import Foundation
import FoundationModels
import OboloCore
import PDFKit
import Testing

struct MailPreviewTests {
    @Test func evidenceAndPrefill() {
        #expect(!MailAnalysis.supportsBilling("Invoice paid. Total €24."))
        #expect(MailAnalysis.supportsBilling("Your subscription renews on Friday."))
        let suggestion = MailSuggestion(name: "Fieldnotes", event: .ongoing,
            excerpt: "Your monthly subscription was charged €4.99.", subject: "Receipt", date: Date())
        #expect(suggestion.prefill.price == Decimal(string: "4.99"))
        #expect(suggestion.prefill.currency == "EUR")
        #expect(suggestion.prefill.cycle == .monthly)
        let change = MailSuggestion(name: "Fieldnotes", event: .ongoing,
            excerpt: "Your monthly plan changes from €5 to €7.", subject: "Changes", date: Date())
        #expect(change.prefill.price == nil)
        #expect(change.prefill.anchorDate == nil)
    }

    @Test func billingPDFSelection() throws {
        let pdf = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: pdf as CFMutableData))
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 100)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        let text = NSAttributedString(string: "Monthly renewal", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        context.textPosition = CGPoint(x: 20, y: 40)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        context.endPDFPage()
        context.closePDF()
        let attachment = "--mail\r\nContent-Type: application/pdf; name=invoice.pdf\r\nContent-Transfer-Encoding: base64\r\n\r\n" + (pdf as Data).base64EncodedString() + "\r\n--mail--"
        #expect(MailReader.invoiceText(in: attachment).first?.contains("Monthly renewal") == true)
        #expect(MailReader.invoiceText(in: attachment.replacingOccurrences(of: "invoice.pdf", with: "photo.pdf")).isEmpty)
    }

    @Test func modelSelectsOriginalEvidence() async throws {
        guard case .available = SystemLanguageModel.default.availability else { return }
        let body = "Your Fieldnotes monthly subscription was charged €4.99 on 12 October."
        let message = BillingMessage(subject: "October receipt", sender: "Fieldnotes", body: body, source: "")
        let results = try await MailAnalysis.analyze(message, date: Date())
        let suggestion = try #require(results.first)
        #expect(suggestion.name == "Fieldnotes")
        #expect(suggestion.excerpt == body)
    }
}
