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
        property calls : 0
        on readmail(argv)
            set my calls to (my calls) + 1
            set pid to current application's NSProcessInfo's processInfo()'s processIdentifier()
            return (item 1 of argv) & "/" & (pid as text) & "/" & (my calls as text)
        end readmail
        """
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        compiler.arguments = ["-o", url.path, "-e", source]
        try compiler.run()
        compiler.waitUntilExit()
        try #require(compiler.terminationStatus == 0)
        let reader = MailReader(scriptURL: url)
        for expected in [1, 2] {
            let reply = try await reader.execute(["synthetic"])
            #expect(String(decoding: reply, as: UTF8.self) == "synthetic/\(ProcessInfo.processInfo.processIdentifier)/\(expected)")
        }
    }

    @Test @MainActor func completedScanDistinguishesSubjectsFromAnalyzedMessages() {
        let finder = MailFinder()
        finder.subjectCount = 31
        finder.total = 4
        finder.checked = 2
        #expect(finder.scanSummary == "31 subjects checked · 4 billing matches · 2 messages read on this Mac")
        finder.checked = 1
        #expect(finder.scanSummary == "31 subjects checked · 4 billing matches · 1 message read on this Mac")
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
        func boxes(_ paths: [[String]]) -> [ScanMailbox] {
            paths.enumerated().map { ScanMailbox(path: $0.element, handle: $0.offset + 1) }
        }
        let inbox = ["INBOX"]
        let archive = ["[Gmail]", "Tutti i messaggi"]
        let flat = ScanMailbox(path: ["[Gmail]/All Mail"], handle: 42)
        #expect(ScanMailbox.select(from: boxes([inbox]) + [flat]) == [flat])
        #expect(ScanMailbox.select(from: boxes([inbox, ["[Gmail]"], archive, ["[Gmail]", "Spam"]])).map(\.path) == [archive])
        #expect(ScanMailbox.select(from: boxes([inbox, ["[Gmail]"], ["Archive"], ["Receipts"], ["Trash"], ["Trash", "2024"]])).map(\.path) == [inbox, ["Archive"], ["Receipts"]])
    }

    @Test func appleMailListsBillingSubjectsAndIntermediariesOncePerMessage() {
        let inbox = ScanMailbox(path: ["INBOX"], handle: 1)
        let folder = ScanMailbox(path: ["Receipts"], handle: 2)
        let fetched = Date(timeIntervalSince1970: 1_796_126_400)
        var rows = (0..<320).map { i in
            MailHeader(id: String(i), subject: i >= 250 ? "Receipt" : "Hello", identity: "message-\(i)@mail.example.test",
                       age: Double(i), sender: "Example Shop <shop@example.test>")
        }
        rows.append(MailHeader(id: "pp", subject: "Hai inviato denaro", identity: "", age: 10, sender: "PayPal <service@paypal.it>"))
        let entries = AppleMailListing.entries(rows, mailbox: inbox, fetched: fetched)
        #expect(entries.count == 71)
        #expect(entries.first?.header.id == "message-250@mail.example.test" && entries.first?.localID == "250")
        #expect(entries.first?.header.date == fetched.addingTimeInterval(-250))
        #expect(entries.first?.header.sender == "Example Shop <shop@example.test>")
        #expect(entries.last?.header.id == "local-1-pp")
        // A label copy keeps its RFC Message-ID, so the scan lists it once.
        let copies = AppleMailListing.entries(rows, mailbox: folder, fetched: fetched)
        #expect(Set(copies.map(\.header.id)).subtracting(entries.map(\.header.id)) == ["local-2-pp"])
    }

    static func sampleInvoicePDF(_ content: String = "Monthly renewal") throws -> Data {
        let pdf = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: pdf as CFMutableData))
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 100)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        let text = NSAttributedString(string: content, attributes: [.font: NSFont.systemFont(ofSize: 14)])
        context.textPosition = CGPoint(x: 20, y: 40)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        context.endPDFPage()
        context.closePDF()
        return pdf as Data
    }

    @Test func billingPDFSelection() throws {
        let pdf = try Self.sampleInvoicePDF()
        let attachment = "--mail\r\nContent-Type: application/pdf; name=invoice.pdf\r\nContent-Transfer-Encoding: base64\r\n\r\n" + pdf.base64EncodedString() + "\r\n--mail--"
        #expect(MailReader.invoiceText(in: attachment).first?.contains("Monthly renewal") == true)
        #expect(MailReader.invoiceText(in: attachment.replacingOccurrences(of: "invoice.pdf", with: "photo.pdf")).isEmpty)
    }

    @Test func appleMailReadsInvoicePDFsUnderAGenericType() throws {
        let pdf = try Self.sampleInvoicePDF("Totale da pagare 29,90 €")
        func part(_ type: String, _ name: String, _ bytes: Data) -> String {
            "--mail\r\nContent-Type: \(type); name=\"\(name)\"\r\nContent-Disposition: attachment; filename=\"\(name)\"\r\n" +
                "Content-Transfer-Encoding: base64\r\n\r\n" + bytes.base64EncodedString() + "\r\n--mail--"
        }
        let name = "FATTURA_2026_61_AB01234567.pdf"
        for type in ["application/octet-stream", "application/download", "application/x-pdf"] {
            #expect(MailReader.invoiceText(in: part(type, name, pdf)).first?.contains("29,90") == true, "\(type)")
        }
        let junk = Data([0x50, 0x4B, 0x03, 0x04]) + Data(repeating: 0x41, count: 500)
        #expect(MailReader.invoiceText(in: part("application/octet-stream", name, junk)).isEmpty)
        #expect(MailReader.invoiceText(in: part("application/octet-stream", "FATTURA_2026_61.zip", pdf)).isEmpty)
        #expect(MailReader.looksLikePDF(pdf) && !MailReader.looksLikePDF(junk))
    }
}
