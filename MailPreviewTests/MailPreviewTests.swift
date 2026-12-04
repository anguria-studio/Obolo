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

    @Test func appleMailLinksOpenTheMessageByItsMessageID() throws {
        let mail = try #require(MailSourceLink.appleMail(messageID: "<one/two@sender.test>", discoveredID: "one/two@sender.test"))
        #expect(mail.absoluteString.removingPercentEncoding == "message://<one/two@sender.test>")
        #expect(MailSourceLink.appleMail(messageID: "123", discoveredID: "") == nil)
    }

    // MARK: Every account in Mail

    static func account(_ id: String, _ address: String = "", name: String? = nil) -> MailAccount {
        MailAccount(id: id, name: id.capitalized, address: address, fullName: name)
    }

    @Test func aScanSearchesEveryAccountNewestMonthFirst() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: calendar)
        let home = MailScanAccount(account: Self.account("home"),
                                   mailboxes: [ScanMailbox(path: ["INBOX"], handle: 1), ScanMailbox(path: ["Archive"], handle: 2)])
        let studio = MailScanAccount(account: Self.account("studio"), mailboxes: [ScanMailbox(path: ["All Mail"], handle: 1)])
        let empty = MailScanAccount(account: Self.account("empty"), mailboxes: [])
        let plan = AppleMailSearch.plan(months: window.months, accounts: [home, empty, studio])
        // Every folder of every account, once per month; an account without folders adds nothing.
        #expect(plan.count == window.months.count * 3)
        // The newest month of every account comes before any older month.
        #expect(plan.prefix(3).map(\.accountID) == ["home", "home", "studio"])
        #expect(plan.prefix(3).allSatisfy { $0.period == window.months[0] })
        #expect(plan[3].period == window.months[1])
        // Handles are numbered per account: the account tells the two folder 1s apart.
        #expect(plan.prefix(3).map { "\($0.accountID)/\($0.mailbox.handle)" } == ["home/1", "home/2", "studio/1"])
        let folders = AppleMailSearch.diveFolders([home, empty, studio])
        #expect(folders.map { "\($0.accountID)/\($0.mailbox.label)" } == ["home/INBOX", "home/Archive", "studio/All Mail"])
        #expect(AppleMailSearch.plan(months: window.months, accounts: []).isEmpty)
    }

    @Test func messagesWithoutAMessageIDStayApartAcrossAccounts() {
        let inbox = ScanMailbox(path: ["INBOX"], handle: 1)
        let fetched = Date(timeIntervalSince1970: 1_796_126_400)
        let rows = [
            MailHeader(id: "7", subject: "Your receipt", identity: "", age: 10, sender: "Shop <shop@example.test>"),
            MailHeader(id: "8", subject: "Your receipt", identity: "same@mail.example.test", age: 10, sender: "Shop <shop@example.test>"),
        ]
        let home = AppleMailListing.entries(rows, mailbox: inbox, account: "home", fetched: fetched)
        let studio = AppleMailListing.entries(rows, mailbox: inbox, account: "studio", fetched: fetched)
        #expect(home.map(\.header.id) == ["local-home-1-7", "same@mail.example.test"])
        #expect(studio.map(\.header.id) == ["local-studio-1-7", "same@mail.example.test"])
        #expect(home.allSatisfy { $0.accountID == "home" } && studio.allSatisfy { $0.accountID == "studio" })
        // A dive keeps the account too, so the message is fetched from the right one.
        #expect(AppleMailListing.diveEntries(rows, mailbox: inbox, account: "studio", fetched: fetched).first?.accountID == "studio")
    }

    @Test @MainActor func theOwnerIsEveryAccountTogether() throws {
        func header(_ id: String, to: String) -> MailTriage.Header {
            MailTriage.Header(id: id, sender: "Shop <shop@example.test>", subject: "Receipt", date: .now, snippet: "", to: to)
        }
        let headers = [
            header("1", to: "Ana Lima <ana.lima@example.test>"),
            header("2", to: "Studio Bruma <hello@bruma.example>"),
            header("3", to: "Studio Bruma <hello@bruma.example>"),
        ]
        let owner = try #require(MailOwner.derive(accounts: [
            .init(address: "ana.lima@example.test", name: "Ana Lima"),
            .init(address: "Hello <hello@bruma.example>", name: nil),
            .init(address: "ana.lima@example.test", name: "ANA LIMA"),
        ], headers: headers))
        #expect(owner.addresses == ["ana.lima@example.test", "hello@bruma.example"])
        #expect(owner.names == ["Ana Lima", "Studio Bruma"])
        #expect(owner.isOwnerAddress("hello@bruma.example") && owner.isOwnerName("Bruma"))
        // One account is the single-account owner, as before.
        #expect(MailOwner.derive(accounts: [.init(address: "ana.lima@example.test", name: nil)], headers: headers)
                == MailOwner.derive(address: "ana.lima@example.test", name: nil, headers: headers))
        #expect(MailOwner.derive(accounts: [.init(address: nil, name: " ")], headers: headers) == nil)
    }

    @Test @MainActor func aSourceNamesEveryAccountAsItsOwner() {
        var source = MailScan.Source(list: { _, _ in MailScan.Page(ids: []) }, header: { _ in throw FinderError("unused") },
                                     message: { _, _ in throw FinderError("unused") }, extract: { _, _, _ in [] },
                                     sourceURL: { _ in nil }, isMessageLevel: { _ in true })
        source.ownerAddress = "ana.lima@example.test"
        source.otherOwners = [.init(address: "hello@bruma.example", name: "Studio Bruma")]
        #expect(source.owners.map(\.address) == ["ana.lima@example.test", "hello@bruma.example"])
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
