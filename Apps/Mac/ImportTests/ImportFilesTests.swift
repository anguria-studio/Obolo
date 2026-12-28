import CoreGraphics
import CoreText
import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Files chosen for Import: PDF invoices and receipts, read into the same list as mail. Every
/// message, PDF, brand and amount here is invented and built in code; the extraction is
/// injected, so no test calls the on-device model.
@Suite struct ImportFilesTests {
    typealias P = MailFinderPresentation
    typealias T = MailFinderPresentationTests

    // MARK: Fixtures

    /// A PDF whose pages carry `pages` as text, one line per "\n". An empty string makes a
    /// page with a drawing and no text, as a scan has.
    static func pdf(_ pages: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        for page in pages {
            context.beginPDFPage(nil)
            if page.isEmpty {
                context.setFillColor(CGColor(gray: 0.5, alpha: 1))
                context.fill(CGRect(x: 40, y: 40, width: 300, height: 300))
            }
            var y: CGFloat = 800
            for line in page.split(separator: "\n") {
                let text = NSAttributedString(string: String(line), attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
                context.textPosition = CGPoint(x: 40, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(text), context)
                y -= 16
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static let fern = MerchantIdentity(name: "Fernhill Water", key: "fernhill water", domain: "fernhill.example")
    static let loom = MerchantIdentity(name: "Loomwise", key: "loomwise", domain: "loomwise.example")

    static func evidence(_ merchant: MerchantIdentity = fern, _ kind: MailEvidence.Kind = .charge, amount: String? = "38.20",
                         id: String = "x", date: Date = T.date(2026, 7, 20)) -> MailEvidence {
        MailEvidence(messageID: id, date: date, channel: .direct, merchant: merchant, kind: kind,
                     amount: amount.flatMap { Decimal(string: $0) }, currency: amount == nil ? nil : "EUR",
                     statedCycle: .monthly, excerpt: "Total 38,20 €", subject: "Your bill")
    }

    /// A reader whose extraction is fixed, and which records what it was given.
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var _documents: [MailExtraction.Document] = []
        var documents: [MailExtraction.Document] { lock.withLock { _documents } }
        func add(_ document: MailExtraction.Document) { lock.withLock { _documents.append(document) } }
    }

    static func reader(_ calls: Calls = Calls(), document: [MailEvidence] = [], fails: Bool = false) -> ImportFileReader {
        ImportFileReader(extractDocument: { document_ in
            calls.add(document_)
            if fails { throw FinderError("Declined") }
            return document.map { item in
                MailEvidence(messageID: document_.messageID, date: document_.date, channel: .direct, merchant: item.merchant,
                             kind: item.kind, amount: item.amount, currency: item.currency, statedCycle: item.statedCycle,
                             reference: item.reference, excerpt: item.excerpt)
            }
        })
    }

    // MARK: Reading a file

    @Test func outcomesForFilesThatGiveNothing() async throws {
        let calls = Calls()
        let nothing = Self.reader(calls, document: [Self.evidence(Self.fern, .other, amount: nil)])
        let pdf = Self.pdf(["Fernhill Water\nHello"])
        #expect(await nothing.read(pdf, name: "hello.pdf", fileDate: nil, url: nil).outcome == .nothingToAdd)
        #expect(await nothing.read(Data("not a pdf".utf8), name: "fake.PDF", fileDate: nil, url: nil).outcome == .notPDF)
        #expect(await nothing.read(Data("%PDF-1.4 broken".utf8), name: "broken.pdf", fileDate: nil, url: nil).outcome == .couldNotOpen)
        let failing = Self.reader(document: [Self.evidence()], fails: true)
        #expect(await failing.read(pdf, name: "hello.pdf", fileDate: nil, url: nil).outcome == .couldNotRead)
        let tooLarge = Data(count: ImportFileReader.maxBytes + 1)
        #expect(await nothing.read(tooLarge, name: "big.pdf", fileDate: nil, url: nil).outcome == .tooLarge)
        // The same content again is one file: not read twice.
        let first = await nothing.read(pdf, name: "hello.pdf", fileDate: nil, url: nil)
        let again = await nothing.read(pdf, name: "copy of hello.pdf", fileDate: nil, url: nil, known: [first.key!])
        #expect(again.duplicate)
        #expect(calls.documents.count == 2)
    }

    @Test func aTooLargeFileOnDiskIsNotOpened() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ImportFilesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("huge.pdf")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(ImportFileReader.maxBytes + 1))
        try handle.close()
        let read = await Self.reader().read(url, known: [])
        #expect(read.outcome == .tooLarge)
        #expect(read.key == nil)
        #expect(await Self.reader().read(folder.appendingPathComponent("missing.pdf"), known: []).outcome == .couldNotOpen)
    }

    @Test func aPDFBillIsReadAsADocumentWithNoSender() async throws {
        let calls = Calls()
        let reader = Self.reader(calls, document: [Self.evidence()])
        let data = Self.pdf(["Fernhill Water\nCustomer 0042\nInvoice July 2026", "Charges\nTotal due 38,20 EUR"])
        let read = await reader.read(data, name: "fernhill-july.pdf", fileDate: T.date(2026, 7, 21), url: nil)
        #expect(read.outcome == .found)
        let document = try #require(calls.documents.first)
        #expect(document.sender.isEmpty)
        #expect(document.subject.isEmpty)
        #expect(document.text.contains("Total due 38,20 EUR"))
        let item = try #require(read.evidence.first)
        // The payment was read on page 2, the only page stating it.
        #expect(item.file == FileSource(name: "fernhill-july.pdf", page: 2))
        #expect(item.messageID == read.key)
    }

    private static let subscriptionBill = """
        Subscription invoice
        Invoice number 8803
        Monthly subscription
        Fernhill Cloud Premium
        Renews monthly. Your payment was successful.
        Amount paid EUR 12.50
        """

    @Test(arguments: [false, true])
    func aPrintedMerchantGroundsAReceiptWithoutAModel(scanned: Bool) async throws {
        let heading = scanned ? "Fernhill Cloud\nPAID" : "Fernhill Cloud PAID"
        let text = "\(heading)\n\(Self.subscriptionBill)\nThank you for subscribing to Fernhill Cloud."
        let reader = ImportFileReader(extractDocument: { document in
            guard case .receipt(let found) = MailExtraction.gate(document) else {
                Issue.record("A confirmed merchant and a single payment should need no model")
                return []
            }
            return found
        }, recognizePDF: { _, _ in [.init(page: 1, text: text, rows: [])] })
        let read = await reader.read(Self.pdf([scanned ? "" : text]), name: "invoice.pdf", fileDate: nil, url: nil)
        #expect(read.outcome == .found)
        #expect(read.evidence.count == 1)
        let payment = try #require(read.evidence.first)
        #expect(payment.merchant.name == "Fernhill Cloud")
        #expect(payment.amount == Decimal(string: "12.50"))
        #expect(payment.currency == "EUR")
        #expect(payment.statedCycle == .monthly)
    }

    @Test(arguments: [
        ("Fernhill Cloud", "Invoice to Jamie Green"),
        ("Fernhill Cloud", "Thank you for subscribing to Loomwise."),
        ("Fernhill Cloud", "Thank you for subscribing to Fernhill Cloud.\nSold by Loomwise"),
        ("Fernhill Cloud", "Bill to: Fernhill Cloud\nThank you for subscribing to Fernhill Cloud."),
        ("Monthly subscription", "Thank you for subscribing to Monthly subscription.")
    ])
    func anUnconfirmedMerchantLeavesThePDFForTheModel(heading: String, ending: String) {
        let text = "\(heading) PAID\n\(Self.subscriptionBill)\n\(ending)"
        let message = BillingMessage(subject: "", sender: "", body: text, source: "")
        let document = MailExtraction.Document(message, date: T.date(2026, 7, 21), messageID: "file:1", channel: .direct)
        guard case .model = MailExtraction.gate(document) else {
            Issue.record("An unnamed charge must not bypass the model")
            return
        }
        let fallback = MailExtraction.evidence(for: document, proposed: nil)
        #expect(ImportFileRules.grounded(fallback).isEmpty)
    }

    @Test func aPDFWithoutTextIsNotRead() async {
        let calls = Calls()
        let read = await Self.reader(calls, document: [Self.evidence()]).read(Self.pdf(["", ""]), name: "scan.pdf", fileDate: nil, url: nil)
        #expect(read.outcome == .noText)
        #expect(calls.documents.isEmpty)
    }

    @Test func onlyTheFirstTenPagesOfAPDFAreRead() throws {
        let pages = (1...12).map { "Page \($0) text" }
        let text = try #require(PDFText.read(Self.pdf(pages), pages: ImportFileReader.maxPDFPages))
        #expect(text.pages.count == 10)
        #expect(text.pages.last?.contains("Page 10") == true)
        #expect(!text.pages.joined().contains("Page 11"))
        #expect(PDFText.read(Data("%PDF-1.4 broken".utf8), pages: 10) == nil)
    }

    @Test func aPDFThatGroundsNoSinglePaymentGivesNothing() async {
        let data = Self.pdf(["Summary of your accounts\nFernhill 38,20\nLoomwise 9,99"])
        let twoMerchants = Self.reader(document: [Self.evidence(), Self.evidence(Self.loom, amount: "9.99")])
        #expect(await twoMerchants.read(data, name: "summary.pdf", fileDate: nil, url: nil).outcome == .nothingToAdd)
        let twoAmounts = Self.reader(document: [Self.evidence(id: "a"), Self.evidence(amount: "41.00", id: "b")])
        #expect(await twoAmounts.read(data, name: "summary.pdf", fileDate: nil, url: nil).outcome == .nothingToAdd)
        let unnamed = MerchantResolver.identity(named: nil, sender: "")
        let unknown = Self.reader(document: [Self.evidence(unnamed)])
        #expect(await unknown.read(data, name: "summary.pdf", fileDate: nil, url: nil).outcome == .nothingToAdd)
    }

    static let statementLines = [
        "Account statement 1 July – 31 July 2026", "Opening balance 1.204,10",
        "01/07/2026 Card payment Fernhill Water 38,20", "03/07/2026 Transfer received 1.500,00",
        "05/07/2026 Card payment Loomwise 9,99", "08/07/2026 Direct debit Brightline 24,00",
        "12/07/2026 Cash withdrawal 50,00", "15/07/2026 Card payment Corner Bakery 6,40",
        "19/07/2026 Card payment Metro Rides 12,90", "22/07/2026 Direct debit Harbor Mutual 29,16",
        "28/07/2026 Card payment Paperleaf 18,00", "Closing balance 2.515,45",
    ]

    @Test func aBankStatementIsToldByItsShapeNotItsName() async {
        #expect(ImportFileRules.looksLikeStatement(Self.statementLines))
        let calls = Calls()
        let read = await Self.reader(calls, document: [Self.evidence()])
            .read(Self.pdf([Self.statementLines.joined(separator: "\n")]), name: "invoice.pdf", fileDate: nil, url: nil)
        #expect(read.outcome == .statement)
        #expect(calls.documents.isEmpty)
        #expect(P.fileReason(read.outcome) == "looks like a bank statement, not read yet")
    }

    @Test func aBillIsNotAStatementAndUnsureIsNo() {
        let bill = ["Fernhill Water", "Invoice date 20/07/2026", "Period 01/06/2026 – 30/06/2026", "Water 31,40",
                    "Service 6,80", "Total 38,20", "Due by 05/08/2026", "Account balance 0,00"]
        #expect(!ImportFileRules.looksLikeStatement(bill))
        // Many dated amounts but no statement wording, fewer than a statement-sized list.
        let calls = (1...10).map { String(format: "%02d/07/2026 Call to 0000 0,%02d", $0, $0 + 10) }
        #expect(!ImportFileRules.looksLikeStatement(["Brightline Mobile", "Your bill"] + calls))
        // Amounts alone are never days: 12.50 is not a date.
        #expect(ImportFileRules.movementLines(["Item 12.50 25.00", "Item 3.20 6.40"]).count == 0)
    }

    @Test func pageIsKnownOnlyWhenOnePageStatesTheAmount() {
        let pages = ["Invoice 2207\nPeriod July", "Total 1.234,50 EUR", "Thank you"]
        #expect(ImportFileRules.page(of: Decimal(string: "1234.5"), in: pages) == 2)
        #expect(ImportFileRules.page(of: Decimal(string: "1234.5"), in: ["Total 1,234.50"]) == nil)
        #expect(ImportFileRules.page(of: Decimal(string: "9.99"), in: ["Total 9,99", "Paid 9,99"]) == nil)
        #expect(ImportFileRules.page(of: Decimal(string: "9.99"), in: ["Total 19,99", "Paid 9,99"]) == 2)
        #expect(ImportFileRules.page(of: nil, in: pages) == nil)
        #expect(ImportFileRules.spellings(of: Decimal(string: "1234.5")!) == ["1234.50", "1234,50", "1,234.50", "1.234,50", "1 234,50"])
        #expect(ImportFileRules.spellings(of: Decimal(string: "9.99")!) == ["9.99", "9,99"])
    }

    // MARK: One list

    @Test func theSameFileCountsOnceAlsoAgainstKeptResults() {
        var kept = Self.evidence(id: "file:aaa")
        kept.file = FileSource(name: "july.pdf")
        var again = kept
        again.file = FileSource(name: "copy of july.pdf")
        var other = Self.evidence(id: "file:bbb", date: T.date(2026, 8, 20))
        other.file = FileSource(name: "august.pdf")
        let merged = ImportFileRules.merged(mail: [Self.evidence(id: "m@mail.example", date: T.date(2026, 6, 20)), kept],
                                            files: [again, other, other])
        #expect(merged.count == 3)
        #expect(merged.compactMap(\.file?.name) == ["july.pdf", "august.pdf"])
    }

    @Test func anInvoiceMailAlsoBroughtIsOnePaymentByItsReference() {
        let mail = [8, 9, 10, 11].map { month in
            var item = T.mail(T.date(2026, month, 14), .charge, amount: Decimal(string: "11.99"), id: "m\(month)@mail.example")
            item.reference = "INV-\(month)"
            return item
        }
        var pdf = T.mail(T.date(2026, 11, 15), .charge, amount: Decimal(string: "11.99"), id: "file:inv11")
        pdf.reference = "inv-11"
        pdf.file = FileSource(name: "invoice-11.pdf")
        let alone = SubscriptionLedger.build(from: mail, asOf: T.now)
        let merged = ImportFileRules.result(mail: alone, mailEvidence: { mail }, files: [pdf], asOf: T.now)
        let before = alone.candidates.first { $0.merchant.key == T.merchant.key }
        let after = merged.candidates.first { $0.merchant.key == T.merchant.key }
        #expect(after?.basis == before?.basis)
        #expect(after?.lastCharge == before?.lastCharge)
        #expect(after?.nextCharge == before?.nextCharge)
        #expect(after?.price == before?.price)
        #expect(after?.evidence.contains { $0.file != nil } == true)
    }

    @Test func withoutNewFileEvidenceTheMailResultsStandAsTheyAre() {
        let mail = LedgerResult(candidates: [T.candidate()], dismissed: [])
        var built = false
        let same = ImportFileRules.result(mail: mail, mailEvidence: { built = true; return [] }, files: [], asOf: T.now)
        #expect(same.candidates.map(\.id) == ["tinfoil"])
        #expect(!built)
        let evidence = mail.candidates[0].evidence
        let duplicate = ImportFileRules.result(mail: mail, mailEvidence: { evidence }, files: evidence, asOf: T.now)
        #expect(duplicate.candidates.map(\.id) == ["tinfoil"])
    }

    @Test func fileEvidenceJoinsTheMailInOneLedger() {
        let mailEvidence = [7, 8, 9, 10].map { month in
            T.mail(T.date(2026, month, 14), .charge, amount: Decimal(string: "11.99"), id: "m\(month)@mail.example")
        }
        let mail = SubscriptionLedger.build(from: mailEvidence, asOf: T.now)
        var file = T.mail(T.date(2026, 11, 14), .charge, amount: Decimal(string: "11.99"), id: "file:abc")
        file.file = FileSource(name: "november.pdf")
        let merged = ImportFileRules.result(mail: mail, mailEvidence: { mailEvidence }, files: [file], asOf: T.now)
        let candidate = merged.candidates.first { $0.merchant.key == T.merchant.key }
        #expect(candidate?.evidence.contains { $0.file?.name == "november.pdf" } == true)
        #expect(candidate?.evidence.count == 5)
    }

    // MARK: The finder

    @Test @MainActor func filesChosenOnTheStartScreenMakeTheResultsOnTheirOwn() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ImportFilesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bill = folder.appendingPathComponent("fernhill-july.pdf")
        let scan = folder.appendingPathComponent("scan.pdf")
        try Self.pdf(["Fernhill Water\nTotal 38,20 EUR"]).write(to: bill)
        try Self.pdf([""]).write(to: scan)
        let finder = MailFinder()
        finder.reportDirectory = nil
        finder.fileReader = Self.reader(document: [Self.evidence(Self.fern, .charge, amount: "38.20", date: T.date(2026, 11, 20))])
        finder.readFiles([bill, scan, bill])
        #expect(finder.phase == .scanning)
        #expect(finder.fileReading == P.FilesReading(done: 0, total: 3))
        try await Self.waitUntil { finder.phase != .scanning }
        #expect(finder.phase == .finished)
        #expect(finder.fileReading == nil)
        #expect(finder.files.map(\.name) == ["fernhill-july.pdf", "scan.pdf"])
        #expect(finder.files.map(\.outcome) == [.found, .noText])
        #expect(finder.filesRead == 1)
        #expect(!finder.hasMail)
        #expect(P.screen(finder.phase, files: finder.hasFileResults) == .results)
        let row = try #require(finder.candidates.first ?? nil)
        let line = try #require(P.mailLines(row.evidence, now: T.now).first)
        #expect(line.kind == "Receipt · PDF")
        #expect(line.subject == "fernhill-july.pdf")
        #expect(line.linkTitle == "Open")
        #expect(line.sourceURL == bill)
        #expect(P.fileNotices(finder.files) == ["scan.pdf · no text to read"])

        // Kept on disk: the file's name, never its path; Open only this session.
        let store = ImportBackgroundTests.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        let results = try #require(finder.storedResults(endedAt: T.now, added: [:], unseen: false))
        #expect(results.counts.files == 1)
        try store.save(results)
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!raw.contains(folder.path))
        #expect(!raw.contains("fernhill-july.pdf\",\"kind\":\"pdf\",\"url"))
        let loaded = try #require(store.load())
        let relaunched = MailFinder()
        relaunched.reportDirectory = nil
        relaunched.showStored(loaded)
        #expect(relaunched.filesRead == 1)
        #expect(!relaunched.hasMail)
        let kept = try #require(relaunched.candidates.first?.evidence.first)
        #expect(kept.file == FileSource(name: "fernhill-july.pdf"))
        #expect(kept.sourceURL == nil)
        let keptLine = try #require(P.mailLines([kept], now: T.now).first)
        #expect(keptLine.subject == "fernhill-july.pdf")
        #expect(keptLine.sourceURL == nil)
        #expect(P.source(accounts: relaunched.scanAccounts.count, files: relaunched.filesRead, mail: relaunched.hasMail)
                == (name: "Files", detail: "· 1 file"))
    }

    @Test @MainActor func retryAfterRelaunchFindsPaymentWithoutCountingFileTwice() async throws {
        let store = ImportBackgroundTests.temporaryStore()
        let folder = store.directory.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let bills = (1...4).map { folder.appendingPathComponent("bill-\($0).pdf") }
        for (index, bill) in bills.enumerated() {
            try Self.pdf(["Fernhill Water\nBill \(index)\nTotal 38,20 EUR"]).write(to: bill)
        }
        let missing = folder.appendingPathComponent("unmatched-private-name.pdf")
        try Self.pdf(["Loomwise\nTotal 9,99 EUR"]).write(to: missing)
        let first = MailFinder()
        first.reportDirectory = nil
        first.fileReader = ImportFileReader(extractDocument: { document in
            guard let month = document.lines.first(where: { $0.hasPrefix("Bill ") })?.last?.wholeNumberValue else { return [] }
            return [Self.evidence(id: document.messageID, date: T.date(2026, 7 + month, 20))]
        })
        first.readFiles(bills + [missing])
        try await Self.waitUntil { first.phase != .scanning }
        #expect(first.files.map(\.outcome) == [.found, .found, .found, .found, .nothingToAdd])
        #expect(first.filesRead == 5)
        try store.save(#require(first.storedResults(endedAt: T.now, added: [:], unseen: false)))
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!raw.contains(missing.lastPathComponent))
        #expect(!raw.contains(folder.path))

        let renamed = folder.appendingPathComponent("retry.pdf")
        try FileManager.default.moveItem(at: missing, to: renamed)
        let retry = MailFinder()
        retry.reportDirectory = nil
        retry.showStored(try #require(store.load()))
        let calls = Calls()
        retry.fileReader = Self.reader(calls, document: [Self.evidence(Self.loom, amount: "9.99")])
        retry.readFiles(bills + [renamed, renamed])
        try await Self.waitUntil { retry.phase != .scanning }
        #expect(calls.documents.count == 1)
        #expect(retry.files.map(\.outcome) == [.found])
        #expect(retry.filesRead == 5)
        #expect(retry.fileEvidence.map(\.file?.name) == [renamed.lastPathComponent])
        let saved = try #require(retry.storedResults(endedAt: T.now, added: [:], unseen: false))
        #expect(saved.counts.files == 5)
        #expect(saved.unmatchedFileKeys == nil)
    }

    @Test @MainActor func repeatedMissesKeepTheirCountUntilCleared() throws {
        let missed = ImportFileReader.Read(name: "bill.pdf", key: "file:one", outcome: .nothingToAdd, evidence: [])
        let first = MailFinder()
        first.phase = .finished
        first.record(missed)
        let retry = MailFinder()
        retry.showStored(try #require(first.storedResults(endedAt: T.now, added: [:], unseen: false)))
        retry.record(missed)
        #expect(retry.filesRead == 1)
        let again = MailFinder()
        again.showStored(try #require(retry.storedResults(endedAt: T.now, added: [:], unseen: false)))
        again.record(missed)
        again.record(.init(name: missed.name, key: "file:changed", outcome: .nothingToAdd, evidence: []))
        #expect(again.filesRead == 2)
        again.clearEndedResults()
        #expect(again.unmatchedFileKeys.isEmpty)
        again.record(missed)
        #expect(again.filesRead == 1)
    }

    @Test @MainActor func stopEndsAReadOfFilesWhereItIs() async throws {
        let finder = MailFinder()
        finder.reportDirectory = nil
        let gate = AsyncStream<Void>.makeStream()
        finder.fileReader = ImportFileReader(extractDocument: { _ in
            for await _ in gate.stream {}
            try Task.checkCancellation()
            return []
        })
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ImportFilesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("slow.pdf")
        try Self.pdf(["Fernhill Water 38,20"]).write(to: url)
        finder.readFiles([url, url])
        #expect(finder.phase == .scanning)
        finder.cancel()
        gate.continuation.finish()
        #expect(finder.phase == .stopped)
        #expect(finder.fileReading == nil)
        #expect(P.interruption(P.Progress(state: .stopped, files: finder.filesRead, mail: finder.hasMail))?.title == "Reading stopped")
    }

    @Test @MainActor func retryingStoppedFilesClearsTheWarningAndKeepsEachPaymentOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("retry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("first.pdf")
        let second = folder.appendingPathComponent("second.pdf")
        try Self.pdf(["Fernhill Water\nTotal 38,20 EUR"]).write(to: first)
        try Self.pdf(["Loomwise\nTotal 38,20 EUR"]).write(to: second)
        let finder = MailFinder()
        finder.reportDirectory = nil
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        finder.fileReader = ImportFileReader(extractDocument: { document in
            let secondBill = document.text.contains("Loomwise")
            if secondBill {
                for await _ in gate.stream {}
                try Task.checkCancellation()
            }
            return [Self.evidence(secondBill ? Self.loom : Self.fern, id: document.messageID, date: document.date)]
        })

        finder.readFiles([first, second])
        try await Self.waitUntil { finder.fileReading?.done == 1 }
        finder.cancel()
        #expect(finder.phase == .stopped)
        #expect(finder.filesRead == 1)
        gate.continuation.finish()
        finder.readFiles([first, second])
        try await Self.waitUntil { finder.phase != .scanning }
        #expect(finder.phase == .finished)
        #expect(finder.filesRead == 2)
        #expect(finder.candidates.count == 2)

        let saved = try #require(finder.storedResults(endedAt: T.now, added: [:], unseen: false))
        let reopened = MailFinder()
        reopened.showStored(saved)
        let progress = P.Progress(state: P.scanState(reopened.phase), files: reopened.filesRead, mail: reopened.hasMail)
        #expect(P.interruption(progress) == nil)
        #expect(reopened.filesRead == 2)
    }

    @Test @MainActor func filesJoinKeptMailResultsAndAMessageReadTwiceCountsOnce() throws {
        let finder = MailFinder()
        finder.reportDirectory = nil
        let stored = ImportBackgroundTests.sample(unseen: false)
        finder.showStored(stored)
        #expect(finder.phase == .stopped)
        let before = finder.candidates.map(\.id)
        // A file that adds nothing new (here, evidence already kept) leaves the list as it stands.
        let copy = stored.candidates[0].evidence[0]
        finder.record(ImportFileReader.Read(name: "receipt.pdf", key: "file:1", outcome: .found, evidence: [copy]))
        #expect(finder.candidates.map(\.id) == before)
        #expect(finder.candidates[0].evidence.allSatisfy { $0.file == nil })
        // A new bill from a file joins the same ledger as the kept mail.
        var bill = Self.evidence(Self.loom, .charge, amount: "9.99", id: "file:2", date: T.date(2026, 11, 28))
        bill.file = FileSource(name: "loomwise.pdf")
        finder.record(ImportFileReader.Read(name: "loomwise.pdf", key: "file:2", outcome: .found, evidence: [bill]))
        let all = (finder.candidates.flatMap(\.evidence) + finder.dismissed.flatMap(\.evidence))
        #expect(all.contains { $0.file?.name == "loomwise.pdf" })
        #expect(all.filter { $0.messageID == copy.messageID }.count == 1)
        #expect(finder.filesRead == 2)
        #expect(P.source(accounts: finder.scanAccounts.count, files: finder.filesRead, mail: finder.hasMail)
                == (name: "Email", detail: "· 2 accounts and 2 files"))
        // Clear forgets the files with the results.
        finder.clearEndedResults()
        #expect(finder.files.isEmpty)
        #expect(finder.filesRead == 0)
        #expect(finder.phase == .connect)
    }

    @Test @MainActor func keptFilesStayForANewScan() {
        let finder = MailFinder()
        finder.reportDirectory = nil
        var stored = ImportBackgroundTests.sample(unseen: false)
        var fromFile = Self.evidence(Self.loom, .charge, amount: "9.99", id: "file:kept", date: T.date(2026, 11, 28))
        fromFile.file = FileSource(name: "loomwise.pdf")
        stored.dismissed.append(DismissedMerchant(merchant: Self.loom, reason: .oneOff, basis: "One payment.", evidence: [fromFile]))
        stored.counts.files = 1
        finder.showStored(stored)
        #expect(finder.filesRead == 1)
        finder.keepFilesForNewScan()
        #expect(finder.fileEvidence.map(\.messageID) == ["file:kept"])
    }

    /// Waits for `condition`, yielding to the main actor, for at most five seconds.
    @MainActor static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { Issue.record("Timed out"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: Kept results rebuilt

    /// Every kind of row the ledger makes, in synthetic mail: a confirmed series paid by card,
    /// a yearly price change, a cancelled plan with access left, a usage merchant through
    /// PayPal, a one-off, and a refund.
    static func richMail() -> [MailEvidence] {
        let streamly = "Streamly <billing@streamly.example>", paypal = "PayPal <service@paypal.it>"
        var mail = Fixture.series("s", from: "2026-07-15", count: 5, sender: streamly).map { item in
            var item = item
            item.paymentMethod = "Card ending 0000"
            item.reference = "ST-" + item.messageID
            return item
        }
        let vault = "Vault Notes <billing@vaultnotes.example>"
        mail += [Fixture.mail("y1", "2024-12-10", from: vault, amount: "17.07", method: "Card ending 1111"),
                 Fixture.mail("y2", "2025-12-10", from: vault, amount: "18.29", method: "Card ending 1111")]
        let cloudbox = "Cloudbox <billing@cloudbox.example>"
        mail += Fixture.series("c", from: "2026-07-03", count: 5, sender: cloudbox, product: "Cloudbox 2 TB Monthly", amount: "9.99")
            + [Fixture.mail("cancel", "2026-11-20", .cancelled, from: cloudbox, product: "Pro storage plan", access: "2026-12-03")]
        mail.append(Fixture.mail("auth", "2026-01-04", .authorization, from: paypal, name: "Uber Payments BV"))
        var date = "2026-01-06"
        for index in 0..<36 {
            let amount = String(format: "%.2f", 6.4 + Double((index * 37) % 23) * 1.13)
            let name = index.isMultiple(of: 3) ? "Uber BV" : "Uber Payments BV"
            mail.append(Fixture.mail("ride-\(index)", date, from: paypal, name: name, amount: amount, method: "PayPal balance"))
            date = Fixture.shift(date, days: 2 + (index * 5) % 13)
        }
        mail += [Fixture.mail("pl-auth", "2026-10-04", .authorization, from: paypal, name: "Paper Ledger"),
                 Fixture.mail("pl-charge", "2026-10-05", from: paypal, name: "Paper Ledger", amount: "10")]
        let forge = "Pixel Forge <billing@pixelforge.example>"
        mail += [Fixture.mail("pf-c", "2026-11-10", from: forge, amount: "12.00", cycle: .monthly),
                 Fixture.mail("pf-r", "2026-11-12", .refund, from: forge, amount: "12.00")]
        return mail
    }

    /// What a row shows and Add fills, one line per row, so a difference reads as text.
    static func rows(_ result: LedgerResult) -> [String] {
        func day(_ date: Date?) -> String { date.map(Fixture.iso) ?? "-" }
        func text(_ value: (any CustomStringConvertible)?) -> String { value.map(\.description) ?? "-" }
        let candidates: [String] = result.candidates.map { c in
            let rates: String = c.priceTimeline.map { "\($0.effectiveFrom.isoDate)=\($0.price)" }.joined(separator: ",")
            let fields: [String] = [c.id, c.merchant.name, c.merchant.key, text(c.product), "\(c.status)", "\(c.confidence)",
                                    text(c.price), text(c.currency), text(c.cycle.map { "\($0)" }), "\(c.priceVaries)",
                                    day(c.lastCharge), day(c.nextCharge), day(c.accessEnds), text(c.paymentMethod), rates,
                                    day(c.firstCharge), day(c.trackingAnchor), c.basis,
                                    c.evidence.map(\.messageID).joined(separator: ",")]
            return fields.joined(separator: " | ")
        }
        let dismissed: [String] = result.dismissed.map { d in
            let fields: [String] = [d.id, d.merchant.name, d.merchant.key, "\(d.reason)", d.basis,
                                    d.evidence.map(\.messageID).joined(separator: ",")]
            return fields.joined(separator: " | ")
        }
        return candidates + dismissed
    }

    @Test func keptResultsRebuildExactlyAsTheScanLeftThem() throws {
        let original = SubscriptionLedger.build(from: Self.richMail(), asOf: Fixture.asOf)
        #expect(original.candidates.count == 3)
        #expect(Set(original.dismissed.map(\.reason)) == [.usage, .oneOff, .refunded])
        // Through the store, as a relaunch reads them.
        let store = ImportBackgroundTests.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        try store.save(StoredImportResults(ending: .finished, endedAt: Fixture.asOf.addingTimeInterval(86_400 * 2),
                                           counts: .init(accounts: ["Personal"]), error: nil, candidates: original.candidates,
                                           dismissed: original.dismissed, added: [:], unseen: false, mailAsOf: Fixture.asOf))
        let loaded = try #require(store.load())
        let kept = ImportFileRules.evidence(of: LedgerResult(candidates: loaded.candidates, dismissed: loaded.dismissed))
        let rebuilt = SubscriptionLedger.build(from: kept, asOf: try #require(loaded.mailAsOf))
        let before = Self.rows(original), after = Self.rows(rebuilt)
        #expect(after.count == before.count)
        for (a, b) in zip(before, after) { #expect(a == b) }
        #expect(rebuilt.candidates.map(\.prefill) == original.candidates.map(\.prefill))
    }

    @Test @MainActor func aFileAddedToKeptResultsLeavesTheMailRowsAlone() throws {
        let original = SubscriptionLedger.build(from: Self.richMail(), asOf: Fixture.asOf)
        let stored = StoredImportResults(ending: .finished, endedAt: Fixture.asOf, counts: .init(accounts: ["Personal"]),
                                         error: nil, candidates: original.candidates, dismissed: original.dismissed,
                                         added: [:], unseen: false)
        let finder = MailFinder()
        finder.reportDirectory = nil
        finder.showStored(stored)
        #expect(finder.mailAsOf == Fixture.asOf)
        var bill = Self.evidence(Self.loom, .charge, amount: "9.99", id: "file:loom", date: Fixture.day("2026-11-28"))
        bill.file = FileSource(name: "loomwise.pdf")
        finder.record(ImportFileReader.Read(name: "loomwise.pdf", key: "file:loom", outcome: .found, evidence: [bill]))
        let merged = LedgerResult(candidates: finder.candidates, dismissed: finder.dismissed)
        let mailRows = Self.rows(merged).filter { !$0.contains("file:loom") }
        #expect(mailRows == Self.rows(original))
        #expect(Self.rows(merged).contains { $0.contains("file:loom") })
        // Kept again, the day they were built as of goes with them.
        #expect(finder.storedResults(endedAt: Fixture.asOf.addingTimeInterval(86_400 * 5), added: [:], unseen: false)?.mailAsOf
                == Fixture.asOf)
    }

    // MARK: A guessed date

    /// Write the invoice bytes directly. On macOS 26, saving through PDFKit can
    /// leave the original creation timestamp even when we change or remove it.
    private static func invoicePDF(creationDate: String?) -> Data {
        let text = "BT /F1 12 Tf 40 800 Td (Fernhill Water) Tj 0 -16 Td (Total 38,20 EUR) Tj ET"
        let metadata = creationDate.map { "/CreationDate (\($0))" } ?? ""
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] "
                + "/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Length \(text.utf8.count) >>\nstream\n\(text)\nendstream",
            "<< \(metadata) >>",
        ]
        var pdf = "%PDF-1.4\n"
        let size = objects.count + 1
        var xref = "xref\n0 \(size)\n0000000000 65535 f \n"
        for (index, object) in objects.enumerated() {
            xref += String(format: "%010ld 00000 n \n", pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = pdf.utf8.count
        pdf += xref + "trailer\n<< /Size \(size) /Root 1 0 R /Info 6 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    @Test func thePDFsOwnDateIsRealAndTheFilesDateAGuess() async throws {
        let reader = Self.reader(document: [Self.evidence()])
        let dated = Self.invoicePDF(creationDate: "D:20260720000000Z")
        #expect(PDFText.read(dated, pages: 1)?.created == Fixture.day("2026-07-20"))
        let fromPDF = try #require(await reader.read(dated, name: "dated.pdf", fileDate: Fixture.day("2026-09-01"), url: nil).evidence.first)
        #expect(fromPDF.date == Fixture.day("2026-07-20"))
        #expect(fromPDF.file?.dateIsGuess == false)

        let undated = Self.invoicePDF(creationDate: nil)
        let undatedText = try #require(PDFText.read(undated, pages: 1))
        #expect(undatedText.created == nil)
        let fromFile = try #require(await reader.read(undated, name: "undated.pdf", fileDate: Fixture.day("2026-09-01"), url: nil).evidence.first)
        #expect(fromFile.date == Fixture.day("2026-09-01"))
        #expect(fromFile.file?.dateIsGuess == true)
        // Nothing known: today, marked as a guess.
        let nothing = try #require(await reader.read(undated, name: "undated.pdf", fileDate: nil, url: nil).evidence.first)
        #expect(Calendar.current.isDateInToday(nothing.date))
        #expect(nothing.file?.dateIsGuess == true)
        // Kept on disk with the results.
        let decoded = try JSONDecoder().decode(MailEvidence.self, from: JSONEncoder().encode(fromFile))
        #expect(decoded.file == FileSource(name: "undated.pdf", dateIsGuess: true))
    }

    static func guessed(_ id: String, _ date: Date, guess: Bool = true) -> MailEvidence {
        var item = T.mail(date, .charge, amount: Decimal(string: "11.99"), id: id)
        item.file = FileSource(name: "\(id).pdf", dateIsGuess: guess)
        return item
    }

    @Test func aSuggestionOnGuessedDatesSaysSoAndSetsNoFirstPayment() throws {
        let files = [8, 9, 10, 11].map { Self.guessed("file:\($0)", T.date(2026, $0, 14)) }
        let candidate = try #require(SubscriptionLedger.build(from: files, asOf: T.now).candidates.first)
        #expect(P.dateIsGuess(candidate.evidence))
        let warning = try #require(P.warning(candidate))
        #expect(warning.hasSuffix("The date is a guess"))
        #expect(P.rowState(candidate, isAdded: false) == .check)
        #expect(P.metaLine(candidate, state: .check, now: T.now).warning == warning)
        #expect(candidate.prefill.anchorDate != nil)
        let prefill = P.prefill(candidate)
        #expect(prefill.anchorDate == nil)
        #expect(!prefill.usesPurchaseEmailDate)
        #expect(prefill.priceTimeline.isEmpty)
        #expect(prefill.price == candidate.price && prefill.cycle == candidate.cycle)
        #expect(P.payingSince(candidate) == nil)
        // With another warning, both, joined.
        var open = candidate
        open.priceVaries = true
        #expect(P.warning(open) == "Price varies · The date is a guess")
    }

    @Test func aDatedPDFOrAMailPaymentMakesTheDatesReal() throws {
        let dated = [10, 11].map { Self.guessed("file:\($0)", T.date(2026, $0, 14), guess: false) }
        #expect(!P.dateIsGuess(dated))
        let mixed = [8, 9, 10].map { Self.guessed("file:\($0)", T.date(2026, $0, 14)) }
            + [T.mail(T.date(2026, 11, 14), .charge, amount: Decimal(string: "11.99"), id: "m11@mail.example")]
        #expect(!P.dateIsGuess(mixed))
        let candidate = try #require(SubscriptionLedger.build(from: mixed, asOf: T.now).candidates.first)
        #expect(P.warning(candidate)?.contains("guess") != true)
        #expect(P.prefill(candidate) == candidate.prefill)
        // No evidence, no guess.
        #expect(!P.dateIsGuess([]))
    }

    // MARK: Counting sources

    @Test func sourcesAreCountedInOneWay() {
        #expect(P.sources(emails: 1, files: 0) == "1 email")
        #expect(P.sources(emails: 28, files: 0) == "28 emails")
        #expect(P.sources(emails: 0, files: 2) == "2 files")
        #expect(P.sources(emails: 0, files: 1) == "1 file")
        #expect(P.sources(emails: 2, files: 1) == "2 emails and 1 file")
        #expect(P.sources(emails: 1, files: 3) == "1 email and 3 files")
        let mail = T.mail(T.date(2026, 11, 20), .charge, amount: 5, id: "m@mail.example")
        let file = Self.guessed("file:a", T.date(2026, 11, 22))
        #expect(P.sources([mail, mail, file]) == "1 email and 1 file")
        #expect(P.sourceNoun([mail]) == "emails")
        #expect(P.sourceNoun([file]) == "files")
        #expect(P.sourceNoun([mail, file]) == "emails and files")
        let item = DismissedMerchant(merchant: Self.loom, reason: .oneOff, basis: "One payment.", evidence: [file, mail])
        #expect(P.dismissedMeta(item, now: T.now, locale: Locale(identifier: "en_GB")).category == "One-off")
        let files = DismissedMerchant(merchant: Self.loom, reason: .refunded, basis: "Refunded.", evidence: [file])
        #expect(P.dismissedMeta(files, now: T.now, locale: Locale(identifier: "en_GB")).info == "Refunded · 1 file")
    }

    // MARK: Words

    @Test func headerSourceSaysMailAndFiles() {
        #expect(P.source(accounts: 3, files: 2, mail: true) == (name: "Email", detail: "· 3 accounts and 2 files"))
        #expect(P.source(accounts: 1, files: 1, mail: true) == (name: "Email", detail: "· 1 account and 1 file"))
        #expect(P.source(accounts: 3, files: 0, mail: true) == (name: "Email", detail: "· 3 accounts"))
        #expect(P.source(accounts: 0, files: 2, mail: false) == (name: "Files", detail: "· 2 files"))
    }

    @Test func footerCountsFilesWithMessages() {
        let mail = P.Progress(state: .finished, checked: 141, inferred: 3, elapsed: 720, files: 2)
        #expect(P.footer(mail) == "141 emails · 2 files · 12 min")
        #expect(P.footer(P.Progress(state: .finished, checked: 1, elapsed: 30, files: 1)) == "1 email · 1 file · 30 s")
        #expect(P.footer(P.Progress(state: .finished, files: 2, mail: false)) == "2 files")
        #expect(P.footer(P.Progress(state: .finished, elapsed: 75, files: 2, mail: false)) == "2 files · 1 min")
        #expect(P.footer(P.Progress(state: .finished, files: 0, mail: false)) == "No files read")
        #expect(P.footer(P.Progress(state: .finished, checked: 141, elapsed: 720)) == "141 emails · 12 min")
        let reading = P.Progress(state: .scanning, files: 0, mail: false, filesReading: .init(done: 1, total: 5))
        #expect(P.footer(reading) == "Reading 2 of 5 files")
        #expect(P.footer(P.Progress(state: .scanning, filesReading: .init(done: 0, total: 1))) == "Reading 1 file")
        #expect(P.status(reading, found: 1, toCheck: 0, added: 0) == "Reading files · 1 found")
        #expect(P.fraction(reading) == 0.2)
        #expect(P.litTicks(reading) == 12)
    }

    @Test func chipAndNoticeSayFilesForAReadOfFiles() throws {
        let reading = P.Progress(state: .scanning, mail: false, filesReading: .init(done: 2, total: 4))
        let chip = try #require(P.chip(reading, ending: .scanning, found: 1, toCheck: 0, unseen: false, files: true))
        #expect(chip.label == "Reading files · 1 found")
        #expect(chip.percentText == "50%")
        let done = try #require(P.chip(nil, ending: .finished, found: 2, toCheck: 1, unseen: true, files: true))
        #expect(done.label == "Files read · 2 found · 1 to check")
        #expect(done.accessibility == "Files read, 2 found, 1 to check. Open Import")
        // A mail scan keeps saying Mail.
        #expect(P.chip(nil, ending: .finished, found: 2, toCheck: 0, unseen: true)?.label == "Email read · 2 found")
        #expect(P.endNotice(ending: .finished, found: 2, toCheck: 0, files: true) == .init(title: "Files read", body: "2 found"))
        #expect(P.endNotice(ending: .finished, found: 2, toCheck: 0)?.title == "Email read")
    }

    @Test func fileNoticesSayWhyEachFileGaveNothing() {
        let files = [
            ImportedFile(id: 0, key: "file:a", name: "bill.pdf", outcome: .found),
            ImportedFile(id: 1, key: "file:b", name: "a.pdf", outcome: .nothingToAdd),
            ImportedFile(id: 2, key: "file:c", name: "scan.pdf", outcome: .noText),
            ImportedFile(id: 3, key: nil, name: "huge.pdf", outcome: .tooLarge),
            ImportedFile(id: 4, key: "file:d", name: "notes.txt", outcome: .notPDF),
            ImportedFile(id: 5, key: "file:e", name: "broken.pdf", outcome: .couldNotOpen),
        ]
        let lines = P.fileNotices(files, leftOut: 3)
        #expect(lines == ["a.pdf · nothing to add", "scan.pdf · no text to read", "huge.pdf · too large",
                          "notes.txt · not a PDF, image or CSV", "broken.pdf · couldn’t be opened", "3 more files not read · up to 200 at a time"])
        #expect(P.showMore(total: lines.count, shown: P.fileNoticesShown) == "Show 3 more")
        #expect(P.fileNotices([files[0]]).isEmpty)
    }

    @Test func aFileSourceReadsAsAFileInARow() throws {
        var pdf = Self.evidence(Self.fern, .charge, amount: "349.89", id: "file:h", date: T.date(2026, 7, 20))
        pdf.file = FileSource(name: "renewal-2026.pdf", page: 2)
        pdf.sourceURL = URL(fileURLWithPath: "/tmp/renewal-2026.pdf")
        var invoice = pdf
        invoice = MailEvidence(messageID: "file:i", date: T.date(2026, 6, 20), channel: .direct, merchant: Self.fern,
                               kind: .upcomingCharge, file: FileSource(name: "june.pdf"))
        let kept = MailEvidence(messageID: "file:k", date: T.date(2026, 5, 20), channel: .direct, merchant: Self.fern,
                                kind: .priceChange, file: FileSource(name: "may.pdf"))
        let mail = Self.evidence(Self.fern, .charge, id: "m@mail.example", date: T.date(2026, 4, 20))
        let lines = P.mailLines([pdf, invoice, kept, mail], now: T.now)
        #expect(lines.map(\.kind) == ["Receipt · PDF", "Invoice · PDF", "Price change · PDF", "Payment"])
        #expect(lines.map(\.subject) == ["renewal-2026.pdf, page 2", "june.pdf", "may.pdf", "Your bill"])
        #expect(lines.map(\.linkTitle) == ["Open", "Open", "Open", "View"])
        #expect(lines[0].sourceURL == pdf.sourceURL)
        // After a relaunch a file has no link, and is never linked to Mail.
        #expect(lines[2].sourceURL == nil)
        // An email has no link: nothing opens it.
        #expect(lines[3].sourceURL == nil)
    }

    @Test func startAndSettingsWords() {
        #expect(P.privacyNote == "To read your email, Obolo connects only to your mail server, read-only, and Apple Intelligence reads everything on this Mac. It keeps the subscriptions you add and the last scan’s results, never whole emails or files.")
        #expect(P.filesTitle == "Drop statements, invoices or exports")
        #expect(P.filesTypes == "PDF · CSV · Images")
        #expect(P.filesDescription == "Bank statements, invoices, screenshots and CSV exports: PDF · CSV · Images.")
        #expect(P.filesHelp == "PDF invoices, statements, images, or CSV bank statements, read on this Mac")
        #expect(P.emptyList(finished: true, mail: false) == "No subscriptions in these files.")
        #expect(P.emptyList(finished: true, mail: true) == "No new subscriptions in the emails checked.")
        #expect(P.screen(.connect, files: true) == .results)
        #expect(P.screen(.connect) == .start)
        #expect(P.screen(.connecting, files: true) == .start)
    }

    // MARK: Pass 3 hardening regressions

    @Test(arguments: [StoredImportResults.Ending.incomplete, .stopped])
    @MainActor func fileReadOverInterruptedMailPreservesItsWarningAndDeduplicatesStoredPDFs(
        ending: StoredImportResults.Ending
    ) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("obolo-pass3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfBytes = Data("%PDF-1.4\n%%EOF\n".utf8)
        let pdfURL = dir.appendingPathComponent("invoice.pdf")
        try pdfBytes.write(to: pdfURL)
        let storedKey = ImportFileReader.key(pdfBytes)

        let finder = MailFinder()
        finder.reportDirectory = nil
        var stored = ImportBackgroundTests.sample(unseen: false)
        stored.ending = ending
        var existingFile = Self.evidence(Self.loom, .charge, amount: "9.99", id: storedKey, date: T.date(2026, 11, 28))
        existingFile.file = FileSource(name: "invoice.pdf")
        stored.dismissed.append(DismissedMerchant(merchant: Self.loom, reason: .oneOff, basis: "One payment.", evidence: [existingFile]))
        stored.counts.files = 1
        finder.showStored(stored)
        #expect(finder.phase == ending.phase && finder.filesRead == 1)

        var outcomes = [MailFinder.ReadEnded]()
        finder.onReadEnded = { outcomes.append($0) }
        finder.readFiles([pdfURL])
        try await Self.waitUntil { finder.phase != .scanning }

        // The file read finished, but it didn't complete the interrupted mail scan.
        #expect(finder.phase == ending.phase)
        #expect(outcomes.count == 1 && outcomes[0].ending == .finished && outcomes[0].files)
        #expect(finder.lastReadEnding == .finished)
        #expect(finder.filesRead == 1)
    }

    @Test func directoryURLFailsClosedAndSpellingsAndDatesAreSafe() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("obolo-dir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let reader = ImportFileReader { _ in [] }
        let dirResult = await reader.read(dir, known: [])
        #expect(dirResult.outcome == .couldNotOpen)

        #expect(!PDFText.isPlausibleDate(.distantPast, now: T.now))
        #expect(!PDFText.isPlausibleDate(Date(timeIntervalSince1970: 0), now: T.now))
        #expect(PDFText.isPlausibleDate(T.date(2026, 11, 1), now: T.now))

        // Extreme dates must never trap in monthStrip.
        let extreme = Self.evidence(Self.fern, .charge, id: "extreme", date: .distantPast)
        let strip = P.monthStrip([extreme], now: T.now, locale: T.locale)
        #expect(strip.paid.count == P.monthsShown && strip.paid.allSatisfy { !$0 })

        // NBSP thousands separators match in page(of:in:), and negatives/huge decimals stay safe.
        #expect(ImportFileRules.page(of: Decimal(string: "1234.50")!, in: ["Cover", "Total: 1\u{00A0}234,50 €"]) == 2)
        #expect(ImportFileRules.spellings(of: Decimal(string: "-9.99")!).contains("9.99"))
        #expect(ImportFileRules.spellings(of: Decimal.greatestFiniteMagnitude).isEmpty)
    }
}
