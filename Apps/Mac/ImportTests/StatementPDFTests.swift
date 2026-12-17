import CoreGraphics
import CoreText
import Foundation
import OboloCore
import PDFKit
import Testing
@testable import OboloImport

/// Coordinate-aware PDF bank/card statement parsing tests. All statements, accounts, amounts,
/// and merchant names are synthetic fixtures built in code.
@Suite struct StatementPDFTests {
    // MARK: - CoreGraphics Columnar PDF Fixture Builder

    /// Draws positioned text spans across one or more A4 pages so PDFKit extracts realistic
    /// line geometry and word X-coordinates.
    private static func columnarPDF(_ pages: [[(x: CGFloat, y: CGFloat, text: String)]]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        let font = CTFontCreateWithName("Helvetica" as CFString, 9.5, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ]
        for page in pages {
            context.beginPDFPage(nil)
            for item in page {
                let attributed = NSAttributedString(string: item.text, attributes: attrs)
                context.textPosition = CGPoint(x: item.x, y: item.y)
                CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        return components.date!
    }

    // MARK: - Single Signed Column (Revolut-style)

    @Test func parsesSingleSignedColumnMultiPageStatementWithWrappedHeadersAndDescriptions() throws {
        // Mimics a Revolut-style layout: two-line wrapped headers ("Money in" / "/out", "Tax" / "withheld"),
        // month-first dates ("Jan 3, 2026"), wrapped multi-line descriptions, trailing category column,
        // refunds (positive), and skipped Top up / ATM rows.
        let page1: [(CGFloat, CGFloat, String)] = [
            (39, 790, "Account Statement"),
            (39, 770, "Personal Account (EUR)"),
            (39, 755, "Period: Jan 1, 2026 - Mar 31, 2026"),
            // Wrapped two-line table header
            (39, 725, "Date"),
            (124, 725, "Description"),
            (256, 725, "Category"),
            (340, 725, "Money in"),
            (340, 713, "/out"),
            (400, 725, "Balance"),
            (460, 725, "Tax"),
            (460, 713, "withheld"),
            (515, 725, "Fees"),
            // Row 1: regular 2-digit amount (guards against digit-stripping regex bugs)
            (39, 690, "Jan 3, 2026"),
            (124, 690, "LastPass"),
            (256, 690, "Merchant"),
            (340, 690, "-57.10"),
            (400, 690, "1,942.90"),
            // Row 2: recurring subscription charge
            (39, 670, "Jan 4, 2026"),
            (124, 670, "Anthropic"),
            (256, 670, "Merchant"),
            (340, 670, "-21.96"),
            (400, 670, "1,920.94"),
            // Row 3: wrapped multi-line description
            (39, 650, "Jan 8, 2026"),
            (124, 650, "Spotify AB"),
            (256, 650, "Merchant"),
            (340, 650, "-10.99"),
            (400, 650, "1,909.95"),
            (124, 638, "Family Plan Renewal"),
            // Row 4: Top up (should be skipped as non-transaction)
            (39, 616, "Jan 10, 2026"),
            (124, 616, "Top up by card"),
            (256, 616, "Top-up"),
            (340, 616, "+500.00"),
            (400, 616, "2,409.95"),
            // Row 5: Refund (positive credit)
            (39, 596, "Jan 15, 2026"),
            (124, 596, "Google One"),
            (256, 596, "Refund"),
            (340, 596, "+12.43"),
            (400, 596, "2,422.38"),
        ]

        let page2: [(CGFloat, CGFloat, String)] = [
            // Continuation page repeats header
            (39, 770, "Date"),
            (124, 770, "Description"),
            (256, 770, "Category"),
            (340, 770, "Money in"),
            (340, 758, "/out"),
            (400, 770, "Balance"),
            // Row 6: 3-digit amount on page 2
            (39, 735, "Feb 4, 2026"),
            (124, 735, "Anthropic"),
            (256, 735, "Merchant"),
            (340, 735, "-111.94"),
            (400, 735, "2,310.44"),
            // Row 7: March renewal on page 2
            (39, 715, "Mar 4, 2026"),
            (124, 715, "Anthropic"),
            (256, 715, "Merchant"),
            (340, 715, "-111.94"),
            (400, 715, "2,198.50"),
        ]

        let data = Self.columnarPDF([page1, page2])
        let parsed = try #require(StatementPDFParser.parse(data))

        #expect(parsed.inferredCurrency == "EUR")
        #expect(parsed.skippedRows == 1) // Top up skipped
        #expect(parsed.transactions.count == 6)

        // Verify exact cent precision (no leading digit stripping on 57.10 or 111.94)
        let lastPass = try #require(parsed.transactions.first { $0.rawDescription == "LastPass" })
        #expect(lastPass.amount == Decimal(string: "57.10"))
        #expect(lastPass.direction == .debit)
        #expect(lastPass.currency == "EUR")
        #expect(lastPass.pageNumber == 1)
        #expect(lastPass.typeLabel == "Merchant")

        // Verify wrapped multi-line description merged cleanly
        let spotify = try #require(parsed.transactions.first { $0.rawDescription.contains("Spotify") })
        #expect(spotify.rawDescription == "Spotify AB Family Plan Renewal")
        #expect(spotify.amount == Decimal(string: "10.99"))

        // Verify positive refund is classified as credit
        let refund = try #require(parsed.transactions.first { $0.rawDescription == "Google One" })
        #expect(refund.direction == .credit)
        #expect(refund.amount == Decimal(string: "12.43"))

        // Verify page 2 transactions keep pageNumber == 2 and full 3-digit amounts
        let page2Anthropic = parsed.transactions.filter { $0.rawDescription == "Anthropic" && $0.pageNumber == 2 }
        #expect(page2Anthropic.count == 2)
        #expect(page2Anthropic.allSatisfy { $0.amount == Decimal(string: "111.94") && $0.direction == .debit })
    }

    // MARK: - Split Debit / Credit Columns (European / Italian Bank Style)

    @Test func parsesTwoColumnUnsignedEuropeanStatementWithDualDates() throws {
        // Unsigned amounts where X-coordinate decides Dare (debit) vs Avere (credit),
        // with dual booking + value dates ("Data" + "Valuta") and European comma decimals.
        let page: [(CGFloat, CGFloat, String)] = [
            (36, 790, "Estratto conto 01/01/2026 - 31/03/2026 (EUR)"),
            (36, 755, "Data"),
            (100, 755, "Valuta"),
            (168, 755, "Descrizione"),
            (375, 755, "Dare"),
            (445, 755, "Avere"),
            (515, 755, "Saldo"),
            // Debit row in Dare column (x=375)
            (36, 730, "05/01/2026"),
            (100, 730, "06/01/2026"),
            (168, 730, "ADDEBITO SDD FASTWEB SPA"),
            (375, 730, "29,95"),
            (515, 730, "1.470,05"),
            // Credit row in Avere column (x=445)
            (36, 710, "10/01/2026"),
            (100, 710, "10/01/2026"),
            (168, 710, "STIPENDIO AZIENDA SRL"),
            (445, 710, "2.350,00"),
            (515, 710, "3.820,05"),
            // Second debit row in Dare column (x=375)
            (36, 690, "05/02/2026"),
            (100, 690, "06/02/2026"),
            (168, 690, "ADDEBITO SDD FASTWEB SPA"),
            (375, 690, "29,95"),
            (515, 690, "3.790,10"),
        ]

        let data = Self.columnarPDF([page])
        let parsed = try #require(StatementPDFParser.parse(data))

        #expect(parsed.inferredCurrency == "EUR")
        #expect(parsed.transactions.count == 3)

        let debits = parsed.transactions.filter { $0.direction == .debit }
        let credits = parsed.transactions.filter { $0.direction == .credit }
        #expect(debits.count == 2)
        #expect(credits.count == 1)

        #expect(debits[0].amount == Decimal(string: "29.95"))
        #expect(debits[0].rawDescription == "ADDEBITO SDD FASTWEB SPA")
        #expect(credits[0].amount == Decimal(string: "2350.00"))
        #expect(credits[0].rawDescription == "STIPENDIO AZIENDA SRL")
    }

    // MARK: - Multi-Currency Section Switching

    @Test func switchesCurrencyAcrossAccountSections() throws {
        let page: [(CGFloat, CGFloat, String)] = [
            (39, 790, "Multi-Currency Statement"),
            (39, 765, "Personal Account (EUR)"),
            (39, 745, "Date"),
            (124, 745, "Description"),
            (340, 745, "Amount"),
            (415, 745, "Balance"),
            (39, 725, "Jan 5, 2026"),
            (124, 725, "Netflix"),
            (340, 725, "-15.99"),
            (415, 725, "984.01"),
            // Currency switch section
            (39, 685, "Personal Account (USD)"),
            (39, 665, "Date"),
            (124, 665, "Description"),
            (340, 665, "Amount"),
            (415, 665, "Balance"),
            (39, 645, "Jan 8, 2026"),
            (124, 645, "GitHub"),
            (340, 645, "-10.00"),
            (415, 645, "490.00"),
        ]

        let data = Self.columnarPDF([page])
        let parsed = try #require(StatementPDFParser.parse(data))
        #expect(parsed.transactions.count == 2)

        let netflix = try #require(parsed.transactions.first { $0.rawDescription == "Netflix" })
        let github = try #require(parsed.transactions.first { $0.rawDescription == "GitHub" })
        #expect(netflix.currency == "EUR")
        #expect(netflix.amount == Decimal(string: "15.99"))
        #expect(github.currency == "USD")
        #expect(github.amount == Decimal(string: "10.00"))
    }

    // MARK: - Fail-Closed Behavior

    @Test func failsClosedOnHeaderlessUnsignedStatementList() {
        // Unsigned flat list with no Debit/Credit columns and no +/- signs: must return nil
        // so incoming transfers are never misclassified as subscription debits.
        let flatPDF = ImportFilesTests.pdf([ImportFilesTests.statementLines.joined(separator: "\n")])
        #expect(StatementPDFParser.parse(flatPDF) == nil)
    }

    // MARK: - End-to-End ImportFileReader + SubscriptionLedger + Cross-Currency Reconciliation

    @Test func importFileReaderParsesPDFStatementAndPrefersDirectEmailCurrencyOverBankStatement() async throws {
        // Build a 3-month EUR PDF statement containing recurring OpenAI charges in EUR.
        let page: [(CGFloat, CGFloat, String)] = [
            (39, 790, "Account Statement"),
            (39, 770, "Personal Account (EUR)"),
            (39, 745, "Date"),
            (124, 745, "Description"),
            (256, 745, "Category"),
            (340, 745, "Money in"),
            (340, 733, "/out"),
            (405, 745, "Balance"),
            (39, 710, "Jan 12, 2026"),
            (124, 710, "OpenAI"),
            (256, 710, "Merchant"),
            (340, 710, "-18.40"),
            (405, 710, "1,981.60"),
            (39, 690, "Feb 12, 2026"),
            (124, 690, "OpenAI"),
            (256, 690, "Merchant"),
            (340, 690, "-18.65"),
            (405, 690, "1,962.95"),
            (39, 670, "Mar 12, 2026"),
            (124, 670, "OpenAI"),
            (256, 670, "Merchant"),
            (340, 670, "-18.52"),
            (405, 670, "1,944.43"),
            (39, 650, "Jan 15, 2026"),
            (124, 650, "Spotify"),
            (256, 650, "Merchant"),
            (340, 650, "-10.99"),
            (405, 650, "1,933.44"),
            (39, 630, "Feb 15, 2026"),
            (124, 630, "Spotify"),
            (256, 630, "Merchant"),
            (340, 630, "-10.99"),
            (405, 630, "1,922.45"),
            (39, 610, "Mar 15, 2026"),
            (124, 610, "Spotify"),
            (256, 610, "Merchant"),
            (340, 610, "-10.99"),
            (405, 610, "1,911.46"),
            (39, 590, "Feb 20, 2026"),
            (124, 590, "Corner Bakery"),
            (256, 590, "Merchant"),
            (340, 590, "-6.40"),
            (405, 590, "1,905.06"),
            (39, 570, "Mar 18, 2026"),
            (124, 570, "City Transit"),
            (256, 570, "Merchant"),
            (340, 570, "-2.50"),
            (405, 570, "1,902.56"),
        ]

        let pdfData = Self.columnarPDF([page])
        let calls = ImportFilesTests.Calls()
        let reader = ImportFilesTests.reader(calls)

        let result = await reader.read(pdfData, name: "revolut-2026.pdf", fileDate: nil, url: nil)
        #expect(result.outcome == .found)
        // Bank statement PDFs must be parsed deterministically without invoking the LLM extractor.
        #expect(calls.documents.isEmpty)
        #expect(result.evidence.count == 8)

        // Every evidence item should carry PDF source metadata with both page and row indices.
        for item in result.evidence {
            let file = try #require(item.file)
            #expect(file.kind == .pdf)
            #expect(file.name == "revolut-2026.pdf")
            #expect(file.page == 1)
            #expect(file.row != nil)
        }

        // Build ledger from PDF statement alone: Spotify (3 monthly charges = 2 intervals → `.likely`)
        // should be detected cleanly as a monthly EUR subscription.
        let pdfOnlyLedger = SubscriptionLedger.build(from: result.evidence, asOf: Self.date(2026, 3, 20))
        let pdfSpotify = try #require(pdfOnlyLedger.candidates.first { $0.merchant.key == "spotify" })
        #expect(pdfSpotify.confidence == .likely)
        #expect(pdfSpotify.cycle == .monthly)
        #expect(pdfSpotify.price == Decimal(string: "10.99"))
        #expect(pdfSpotify.currency == "EUR")

        // Now combine with a direct USD merchant email receipt for OpenAI/ChatGPT on the same billing date:
        // cross-currency reconciliation must prefer the USD email ($20.00) over the EUR PDF bank statement (€18.52).
        let openAIMerchant = MerchantResolver.identity(named: "ChatGPT", sender: "noreply@tm.openai.com")
        let usdEmail = MailEvidence(
            messageID: "msg-openai-mar",
            date: Self.date(2026, 3, 12),
            channel: .direct,
            merchant: openAIMerchant,
            kind: .charge,
            amount: Decimal(string: "20.00"),
            currency: "USD",
            statedCycle: .monthly,
            excerpt: "ChatGPT Plus — $20.00",
            subject: "Your receipt from OpenAI"
        )
        let combinedLedger = SubscriptionLedger.build(
            from: result.evidence + [usdEmail],
            asOf: Self.date(2026, 3, 20)
        )
        let openAI = try #require(combinedLedger.candidates.first { MerchantResolver.isSame($0.merchant, openAIMerchant) })
        #expect(openAI.currency == "USD")
        #expect(openAI.price == Decimal(string: "20.00"))
    }

    @Test func explicitDRDebitMarkersAreAccepted() throws {
        let page: [(CGFloat, CGFloat, String)] = [
            (40, 740, "Account Statement"),
            (40, 720, "Statement period: 1 Jan 2026 - 31 Mar 2026"),
            (40, 690, "Date"), (120, 690, "Description"), (380, 690, "Amount"),
            (40, 665, "05 Jan 2026"), (120, 665, "SPOTIFY"), (380, 665, "9.99 DR"),
            (40, 645, "05 Feb 2026"), (120, 645, "SPOTIFY"), (380, 645, "9.99 DR"),
            (40, 625, "05 Mar 2026"), (120, 625, "SPOTIFY"), (380, 625, "9.99 DR"),
        ]
        let parsed = try #require(StatementPDFParser.parse(Self.columnarPDF([page]), fallbackCurrency: "EUR"))
        #expect(parsed.transactions.count == 3)
        #expect(parsed.transactions.allSatisfy { $0.direction == .debit && $0.amount == Decimal(string: "9.99") })
    }

    @Test func shortThreeRowStatementRoutesToStatementParserThroughImportReader() async throws {
        let page: [(CGFloat, CGFloat, String)] = [
            (40, 740, "Account Statement"),
            (40, 720, "Currency: EUR"),
            (40, 690, "Date"), (120, 690, "Description"), (380, 690, "Amount"),
            (40, 665, "05 Jan 2026"), (120, 665, "SPOTIFY"), (380, 665, "-10.99"),
            (40, 645, "05 Feb 2026"), (120, 645, "SPOTIFY"), (380, 645, "-10.99"),
            (40, 625, "05 Mar 2026"), (120, 625, "SPOTIFY"), (380, 625, "-10.99"),
        ]
        let calls = ImportFilesTests.Calls()
        let reader = ImportFilesTests.reader(calls)
        let result = await reader.read(Self.columnarPDF([page]), name: "short-statement.pdf", fileDate: nil, url: nil)
        #expect(result.outcome == .found)
        #expect(calls.documents.isEmpty)
        #expect(result.evidence.count == 3)
    }

    @Test func singleInvoiceWithNegativeDiscountLineDoesNotRouteToStatementParser() async throws {
        let page: [(CGFloat, CGFloat, String)] = [
            (40, 740, "CloudHost Invoice #2026-07"),
            (40, 690, "Date"), (120, 690, "Description"), (380, 690, "Amount"),
            (40, 665, "05 Jul 2026"), (120, 665, "Hosting charge"), (380, 665, "20.00"),
            (40, 645, "05 Jul 2026"), (120, 645, "Loyalty discount"), (380, 645, "-5.00"),
            (40, 615, "Total"), (380, 615, "15.00"),
            (40, 560, "This charge appears on your card statement as NORTHWIND"),
        ]
        let expected = MailEvidence(
            messageID: "inv-1",
            date: Self.date(2026, 7, 5),
            channel: .direct,
            merchant: MerchantResolver.identity(named: "CloudHost", sender: ""),
            kind: .charge,
            amount: Decimal(string: "15.00"),
            currency: "EUR",
            excerpt: "Total 15.00"
        )
        let calls = ImportFilesTests.Calls()
        let reader = ImportFilesTests.reader(calls, document: [expected])
        let result = await reader.read(Self.columnarPDF([page]), name: "cloudhost-invoice.pdf", fileDate: nil, url: nil)
        #expect(result.outcome == .found)
        // Must go through the single-invoice extractor rather than importing "-5.00 Loyalty discount" as a charge.
        #expect(calls.documents.count == 1)
        #expect(result.evidence.count == 1)
        #expect(result.evidence[0].amount == Decimal(string: "15.00"))
        #expect(result.evidence[0].merchant.name == "CloudHost")
    }

    @Test func shortScannedStatementStillOCRsPagesBeyondInitialCap() async throws {
        // Minimal blank 11-page PDF (no text layer → forces Vision OCR path).
        let blankPDF = Self.columnarPDF(Array(repeating: [], count: 11))
        let requestedRanges = LockedBox<[Range<Int>]>([])

        func makeRow(page: Int, y: Double, tokens: [(Double, String)]) -> StatementPDFParser.PositionedRow {
            var text = ""
            var positioned: [StatementPDFParser.PositionedToken] = []
            for (idx, item) in tokens.enumerated() {
                if idx > 0 { text += " " }
                let start = (text as NSString).length
                text += item.1
                let len = (item.1 as NSString).length
                let maxX = item.0 + Double(item.1.count) * 6.0
                positioned.append(StatementPDFParser.PositionedToken(
                    text: item.1,
                    minX: item.0,
                    maxX: maxX,
                    range: NSRange(location: start, length: len)
                ))
            }
            let minX = positioned.first?.minX ?? 0
            let maxX = positioned.last?.maxX ?? 0
            return StatementPDFParser.PositionedRow(page: page, y: y, minX: minX, maxX: maxX, text: text, tokens: positioned)
        }

        let page1Rows = [
            makeRow(page: 1, y: 740, tokens: [(40, "Account"), (95, "Statement")]),
            makeRow(page: 1, y: 720, tokens: [(40, "Currency:"), (105, "EUR")]),
            makeRow(page: 1, y: 690, tokens: [(40, "Date"), (120, "Description"), (380, "Amount")]),
            makeRow(page: 1, y: 665, tokens: [(40, "05"), (58, "Jan"), (82, "2026"), (120, "SPOTIFY"), (380, "-10.99")]),
            makeRow(page: 1, y: 645, tokens: [(40, "05"), (58, "Feb"), (82, "2026"), (120, "SPOTIFY"), (380, "-10.99")]),
            makeRow(page: 1, y: 625, tokens: [(40, "05"), (58, "Mar"), (82, "2026"), (120, "SPOTIFY"), (380, "-10.99")]),
        ]
        let page11Rows = [
            makeRow(page: 11, y: 665, tokens: [(40, "05"), (58, "Apr"), (82, "2026"), (120, "SPOTIFY"), (380, "-10.99")]),
        ]

        let reader = ImportFileReader(
            extractDocument: { _ in [] },
            defaultCurrency: "EUR",
            recognizePDF: { _, range in
                requestedRanges.withLock { $0.append(range) }
                if range.lowerBound == 0 {
                    var pages = [DocumentOCR.PageResult(page: 1, text: page1Rows.map(\.text).joined(separator: "\n"), rows: page1Rows)]
                    for p in 2...10 {
                        pages.append(DocumentOCR.PageResult(page: p, text: "Page \(p)", rows: []))
                    }
                    return pages
                }
                return [DocumentOCR.PageResult(page: 11, text: page11Rows.map(\.text).joined(separator: "\n"), rows: page11Rows)]
            }
        )

        let result = await reader.read(blankPDF, name: "scanned-11-pages.pdf", fileDate: nil, url: nil)
        #expect(result.outcome == .found)
        #expect(requestedRanges.value.count == 2)
        #expect(requestedRanges.value.last?.lowerBound == ImportFileReader.maxPDFPages)
        #expect(result.evidence.count == 4)
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { storage = value }
    var value: T { lock.withLock { storage } }
    func withLock(_ body: (inout T) -> Void) { lock.withLock { body(&storage) } }
}
