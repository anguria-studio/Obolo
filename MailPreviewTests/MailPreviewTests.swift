import Foundation
import FoundationModels
import OboloCore
import PDFKit
import Testing

struct MailPreviewTests {
    @Test func mailReaderRunsUnderCallingAppIdentity() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".scpt")
        defer { try? FileManager.default.removeItem(at: url) }
        let source = """
        use framework "Foundation"
        on readmail(argv)
            set pid to current application's NSProcessInfo's processInfo()'s processIdentifier()
            return (item 1 of argv) & "/" & (pid as text)
        end readmail
        """
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        compiler.arguments = ["-o", url.path, "-e", source]
        try compiler.run()
        compiler.waitUntilExit()
        try #require(compiler.terminationStatus == 0)
        let reply = try await Task.detached { try MailReader.execute(script: url, arguments: ["accounts"]) }.value
        #expect(String(decoding: reply, as: UTF8.self) == "accounts/\(ProcessInfo.processInfo.processIdentifier)")
    }

    @Test @MainActor func completedScanDistinguishesSubjectsFromAnalyzedMessages() {
        let finder = MailFinder()
        finder.subjectCount = 31
        finder.checked = 2
        #expect(finder.scanSummary == "31 subjects checked · 2 billing messages analyzed")
        finder.skipped = 1
        #expect(finder.scanSummary == "31 subjects checked · 1 billing message analyzed")
        finder.phase = .scanning
        finder.cancel()
        #expect(finder.phase == .stopped)
    }

    @Test func thirteenCalendarMonthsAreCoveredOnceAcrossDSTAndLeapDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Paris"))
        for (year, month, day, firstYear, firstMonth, firstDay) in [
            (2026, 12, 1, 2025, 11, 1), (2025, 3, 31, 2024, 2, 29)
        ] {
            let now = try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
            let expected = try #require(calendar.date(from: DateComponents(year: firstYear, month: firstMonth, day: firstDay)))
            let window = MailScanWindow(now: now, calendar: calendar)
            #expect(window.start == expected)
            #expect(window.months.last?.start == expected)
            #expect(window.months.first?.end == now.addingTimeInterval(1))
            for (newer, older) in zip(window.months, window.months.dropFirst()) {
                #expect(older.end == newer.start)
            }
        }
    }

    @Test func allMailIncludesArchivesAndFallbackAvoidsSpecialFolders() {
        let inbox = ["INBOX"]
        let archive = ["[Gmail]", "Tutti i messaggi"]
        #expect(ScanMailbox.select(from: [inbox, ["[Gmail]"], archive, ["[Gmail]", "Spam"]]).map(\.path) == [archive])
        #expect(ScanMailbox.select(from: [inbox, ["[Gmail]"], ["Archive"], ["Receipts"], ["Trash"], ["Trash", "2024"]]).map(\.path) == [inbox, ["Archive"], ["Receipts"]])
    }

    @Test func allMatchingSubjectsAreEligibleIncludingOlderReceiptsAndLabelCopies() {
        let inbox = ScanMailbox(path: ["INBOX"])
        let folder = ScanMailbox(path: ["Receipts"])
        let now = Date()
        let rows = (0..<320).map { i in
            BillingCandidate(header: MailHeader(id: String(i), subject: i >= 250 ? "Receipt" : "Hello",
                identity: "message-\(i)", age: Double(i)), mailbox: inbox, date: now.addingTimeInterval(-Double(i)))
        }
        var selector = BillingCandidate.Selector()
        let found = selector.select(rows)
        #expect(found.count == 70)
        #expect(found.first?.header.id == "250")
        #expect(found.last?.header.id == "319")
        let copies = found.map { BillingCandidate(header: $0.header, mailbox: folder, date: $0.date) }
        #expect(selector.select(copies).isEmpty)
    }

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
