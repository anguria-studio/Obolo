import CoreGraphics
import CoreText
import Foundation
import ImageIO
import OboloCore
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import OboloImport

/// End-to-end tests for on-device Vision OCR fallback on scanned (image-only) PDFs,
/// standalone receipt/statement images (PNG/JPEG), and scanned email PDF attachments.
@Suite struct DocumentOCRTests {
    // MARK: - Synthetic Raster Image & Scanned PDF Fixtures

    /// Renders positioned text onto an RGB `CGImage` (no PDF text layer).
    private static func rasterImage(
        width: Int = 1190,
        height: Int = 1684,
        fontSize: CGFloat = 22,
        dark: Bool = false,
        spans: [(x: CGFloat, y: CGFloat, text: String)]
    ) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo
        )!
        let background: CGFloat = dark ? 0.06 : 1
        let foreground: CGFloat = dark ? 0.92 : 0
        ctx.setFillColor(CGColor(red: background, green: background, blue: background, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: foreground, green: foreground, blue: foreground, alpha: 1),
        ]
        for span in spans {
            let attrStr = NSAttributedString(string: span.text, attributes: attrs)
            ctx.textPosition = CGPoint(x: span.x, y: span.y)
            CTLineDraw(CTLineCreateWithAttributedString(attrStr), ctx)
        }
        return ctx.makeImage()!
    }

    private static func encodeImage(_ image: CGImage, type: UTType) -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    /// Embeds raster `CGImage` pages into a PDF with ZERO text layer (simulating a scanned PDF).
    private static func scannedPDF(pages: [CGImage]) -> Data {
        let data = NSMutableData()
        var defaultBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let ctx = CGContext(consumer: consumer, mediaBox: &defaultBox, nil)!
        for img in pages {
            let aspect = CGFloat(img.height) / max(1, CGFloat(img.width))
            var pageBox = CGRect(x: 0, y: 0, width: 595, height: 595 * aspect)
            let boxData = Data(bytes: &pageBox, count: MemoryLayout<CGRect>.size) as CFData
            let pageInfo = [kCGPDFContextMediaBox: boxData] as CFDictionary
            ctx.beginPDFPage(pageInfo)
            ctx.draw(img, in: pageBox)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = 0
        var value: Int { lock.withLock { _value } }
        func increment() { lock.withLock { _value += 1 } }
    }

    // MARK: - Digital PDF Must Skip OCR Completely

    @Test func digitalPDFNeverInvokesOCR() async throws {
        let ocrCalls = Counter()
        let docCalls = ImportFilesTests.Calls()
        let reader = ImportFileReader(
            extractDocument: { doc in
                docCalls.add(doc)
                return [ImportFilesTests.evidence()]
            },
            recognizePDF: { _, _ in
                ocrCalls.increment()
                return []
            }
        )
        let digitalPDF = ImportFilesTests.pdf(["Fernhill Water\nInvoice July 2026\nTotal due 38,20 EUR"])
        let result = await reader.read(digitalPDF, name: "digital.pdf", fileDate: nil, url: nil)
        #expect(result.outcome == .found)
        #expect(ocrCalls.value == 0)
        #expect(docCalls.documents.count == 1)
    }

    // MARK: - Scanned (Image-Only) Single-Bill PDF

    @Test func scannedSingleBillPDFFallsBackToVisionOCR() async throws {
        let img = Self.rasterImage(fontSize: 28, spans: [
            (80, 1520, "Fernhill Water"),
            (80, 1450, "Invoice July 2026"),
            (80, 1380, "Monthly subscription"),
            (80, 1310, "Total due 38.20 EUR"),
        ])
        let pdfData = Self.scannedPDF(pages: [img])

        // Confirm PDFKit sees zero text on the scanned PDF.
        let pdfText = try #require(PDFText.read(pdfData, pages: 1))
        #expect(!DocumentOCR.hasUsableText(pdfText.pages))

        let calls = ImportFilesTests.Calls()
        let reader = ImportFileReader(
            extractDocument: { doc in
                calls.add(doc)
                return [ImportFilesTests.evidence()]
            },
            recognizePDF: { data, pages in DocumentOCR.recognizePDF(data, pages: pages) }
        )

        let result = await reader.read(pdfData, name: "scanned-bill.pdf", fileDate: nil, url: nil)
        #expect(result.outcome == .found)
        let doc = try #require(calls.documents.first)
        #expect(doc.text.localizedCaseInsensitiveContains("Fernhill Water"))
        #expect(doc.text.contains("38.20"))
        let item = try #require(result.evidence.first)
        #expect(item.file?.kind == .pdf)
    }

    // MARK: - Scanned (Image-Only) Bank Statement PDF → StatementPDFParser

    private static func scannedBankStatement(bakeryAmount: String) -> Data {
        // Render an A4-proportioned (1190×1684 = 2× 595×842) columnar bank statement into a bitmap.
        let isDebit = bakeryAmount.hasPrefix("-")
        let img = Self.rasterImage(fontSize: 20, spans: [
            (78, 1580, "Account Statement"),
            (78, 1535, "Personal Account (EUR)"),
            (78, 1480, "Date"),
            (260, 1480, "Description"),
            (530, 1480, "Category"),
            (700, 1480, "Money in/out"),
            (920, 1480, "Balance"),
            // 8 dated transactions across 8 days so looksLikeStatement triggers
            (78, 1420, "Jan 12, 2026"), (260, 1420, "OpenAI"), (530, 1420, "Merchant"), (700, 1420, "-18.40"), (920, 1420, "1,981.60"),
            (78, 1365, "Feb 12, 2026"), (260, 1365, "OpenAI"), (530, 1365, "Merchant"), (700, 1365, "-18.65"), (920, 1365, "1,962.95"),
            (78, 1310, "Mar 12, 2026"), (260, 1310, "OpenAI"), (530, 1310, "Merchant"), (700, 1310, "-18.52"), (920, 1310, "1,944.43"),
            (78, 1255, "Jan 15, 2026"), (260, 1255, "Spotify"), (530, 1255, "Merchant"), (700, 1255, "-10.99"), (920, 1255, "1,933.44"),
            (78, 1200, "Feb 15, 2026"), (260, 1200, "Spotify"), (530, 1200, "Merchant"), (700, 1200, "-10.99"), (920, 1200, "1,922.45"),
            (78, 1145, "Mar 15, 2026"), (260, 1145, "Spotify"), (530, 1145, "Merchant"), (700, 1145, "-10.99"), (920, 1145, "1,911.46"),
            (78, 1090, "Feb 20, 2026"), (260, 1090, "Corner Bakery"), (530, 1090, "Merchant"), (700, 1090, bakeryAmount), (920, 1090, isDebit ? "1,905.06" : "1,917.86"),
            (78, 1035, "Mar 18, 2026"), (260, 1035, "City Transit"), (530, 1035, "Merchant"), (700, 1035, "-2.50"), (920, 1035, isDebit ? "1,902.56" : "1,915.36"),
        ])
        return Self.scannedPDF(pages: [img])
    }

    @Test func scannedBankStatementPDFParsesTabularRowsWithoutLLM() async throws {
        let pdfData = Self.scannedBankStatement(bakeryAmount: "-6.40")
        let llmCalls = ImportFilesTests.Calls()
        let reader = ImportFileReader(
            extractDocument: { doc in
                llmCalls.add(doc)
                return []
            },
            recognizePDF: { data, pages in DocumentOCR.recognizePDF(data, pages: pages) }
        )

        let result = await reader.read(pdfData, name: "scanned-statement.pdf", fileDate: nil, url: nil)
        #expect(result.outcome == .found)
        // Must route through deterministic StatementPDFParser, never the single-bill LLM extractor.
        #expect(llmCalls.documents.isEmpty)
        let spotifyRows = result.evidence.filter { $0.merchant.key == "spotify" }
        #expect(spotifyRows.count == 3)
        let expectedDates = try (1...3).map { month in
            try #require(StatementCSVParser.makeDate(year: 2026, month: month, day: 15))
        }
        #expect(spotifyRows.map(\.date).sorted() == expectedDates)
        for payment in spotifyRows {
            #expect(payment.kind == .charge, "Spotify on \(payment.date)")
            #expect(payment.amount == Decimal(string: "10.99"))
            #expect(payment.currency == "EUR")
            #expect(payment.file?.kind == .pdf && payment.file?.page == 1)
        }
        let bakery = try #require(result.evidence.first { $0.excerpt == "Corner Bakery" })
        #expect(bakery.kind == .charge && bakery.amount == Decimal(string: "6.40") && bakery.currency == "EUR")
        #expect(bakery.date == StatementCSVParser.makeDate(year: 2026, month: 2, day: 20))
        #expect(bakery.file?.page == 1)
    }

    @Test func scannedBankStatementPreservesCredits() throws {
        // Inspect parsed rows before the importer filters out unmatched credits.
        for amount in ["6.40", "+6.40"] {
            let data = Self.scannedBankStatement(bakeryAmount: amount)
            let page = try #require(DocumentOCR.recognizePDF(data, pages: 0..<1).first)
            let statement = try #require(StatementPDFParser.parse(rows: page.rows))
            let bakery = try #require(statement.transactions.first { $0.rawDescription == "Corner Bakery" })
            #expect(bakery.direction == .credit && bakery.amount == Decimal(string: "6.40"))
        }
    }

    @Test func fastVisionDoesNotImportRunningBalances() throws {
        // Check before credit filtering. A blank cell must stay empty even when the
        // running balances suggest a plausible transaction and the next row has a charge.
        for amount in ["-6.40", "+6.40", "6.40", ""] {
            let data = Self.scannedBankStatement(bakeryAmount: amount)
            let page = try #require(DocumentOCR.recognizePDF(data, pages: 0..<1, modes: [.cpuFast]).first)
            let statement = try #require(StatementPDFParser.parse(rows: page.rows))
            let amounts = statement.transactions.map(\.amount)
            #expect(amounts.contains(10.99))
            let expected: Set<Decimal> = [18.40, 18.65, 18.52, 10.99, 6.40, 2.50]
            #expect(Set(amounts).isSubset(of: expected))
            let bakery = statement.transactions.filter { $0.rawDescription == "Corner Bakery" }
            if amount.isEmpty {
                #expect(bakery.isEmpty)
            } else {
                #expect(bakery.count == 1, "Printed amount: \(amount)")
                let item = try #require(bakery.first)
                #expect(item.amount == 6.40 && item.currency == "EUR")
                #expect(item.direction == (amount.hasPrefix("-") ? .debit : .credit))
                #expect(item.date == StatementCSVParser.makeDate(year: 2026, month: 2, day: 20))
            }
            let transit = statement.transactions.filter { $0.rawDescription == "City Transit" }
            #expect(transit.count == 1 && transit.first?.amount == 2.50 && transit.first?.direction == .debit)
        }
    }

    @Test func amountRetryRequiresAnEmptyCellInOneSignedColumn() throws {
        let header = Self.makeRow(y: 740, tokens: [
            ("Date", 39, 59), ("Description", 130, 179), ("Money", 350, 380),
            ("inlout", 384, 407), ("Balance", 460, 495),
        ])
        func row(_ y: Double, _ amount: String?, x: Double = 350) -> StatementPDFParser.PositionedRow {
            var tokens: [(String, Double, Double)] = [("Feb 20, 2026", 39, 97), ("Shop", 130, 160)]
            if let amount { tokens.append((amount, x, x + 28)) }
            tokens.append(("-1,905.06", 460, 502))
            return Self.makeRow(y: y, tokens: tokens)
        }
        let debit = row(700, "-11.99")
        let credit = row(670, "+10.00")
        let gap = row(640, nil)
        let cells = try #require(StatementPDFParser.missingAmountCells(
            in: [header, debit, credit, gap, row(610, "6.40"), row(580, "-6.4")], lineHeight: 8
        ))
        #expect(cells.indices == [3])
        #expect(cells.region.contains(CGPoint(x: 350, y: 640)))
        #expect(cells.region.maxX < 460)
        #expect(!cells.region.contains(CGPoint(x: 350, y: 610)))

        let split = Self.makeRow(y: 740, tokens: [
            ("Date", 39, 59), ("Description", 130, 179), ("Debit", 350, 380),
            ("Credit", 400, 435), ("Balance", 460, 495),
        ])
        let shifted = Self.makeRow(y: 740, tokens: [
            ("Date", 39, 59), ("Description", 130, 179), ("Amount", 400, 435), ("Balance", 460, 495),
        ])
        for rows in [
            [header, debit, row(670, "10.00"), gap],  // Only one signed reference.
            [header, debit, row(670, "+10.00", x: 395), gap],
            [split, debit, credit, gap],
            [shifted, debit, credit, gap],
            [header, debit, credit, header, gap],
            [header, debit, credit, row(640, "-6.4")],
        ] {
            #expect(StatementPDFParser.missingAmountCells(in: rows, lineHeight: 8) == nil)
        }
    }

    @Test(arguments: ["Amount", "Money in/out", "Money inlout", ""])
    func statementSkipsMissingAmountsEvenWithDamagedHeaders(heading: String) throws {
        var columns: [(String, Double, Double)] = [("Date", 39, 59), ("Description", 130, 179)]
        for (index, word) in heading.split(separator: " ").enumerated() {
            let x = 350 + Double(index) * 33
            columns.append((String(word), x, x + 29))
        }
        columns += [("Balance", 460, 495), ("Fees", 535, 565)]
        let header = Self.makeRow(y: 740, tokens: columns)
        func row(_ name: String, _ amount: String?, _ balance: String) -> StatementPDFParser.PositionedRow {
            var tokens: [(String, Double, Double)] = [("Feb 20, 2026", 39, 97), (name, 130, 195)]
            if let amount { tokens.append((amount, 350, 379)) }
            tokens.append((balance, 460, 498))
            return Self.makeRow(y: 690, tokens: tokens)
        }
        let rows = [
            header,
            row("Spotify", "-10.99", "1,911.46"),
            row("Corner Bakery", nil, "1,905.06"),
            row("City Transit", nil, "-1,902.56"),
            row("Refund", "6.40", "EUR 1,917.86"),
            row("Reversal", "+6.40", "1,924.26"),
            row("Missing", nil, "EUR 1,924.26"),
            Self.makeRow(y: 650, tokens: [
                ("Feb 21, 2026", 39, 97), ("Fee Only", 130, 195), ("-1.20", 535, 565),
            ]),
        ]
        let statement = try #require(StatementPDFParser.parse(rows: rows))
        #expect(statement.transactions.map(\.rawDescription) == ["Spotify", "Refund", "Reversal"])
        #expect(statement.transactions.map(\.amount) == [10.99, 6.40, 6.40])
        #expect(statement.transactions.map(\.direction) == [.debit, .credit, .credit])
        #expect(statement.skippedRows == 4)
    }

    @Test func statementDoesNotReinterpretBalancesAsPaidBills() throws {
        let header = Self.makeRow(y: 740, tokens: [
            ("Date", 39, 59), ("Description", 130, 179), ("Amount", 350, 379),
            ("Balance", 460, 495), ("Status", 535, 565),
        ])
        func payment(_ month: String, amount: String?) -> StatementPDFParser.PositionedRow {
            var tokens: [(String, Double, Double)] = [("\(month) 20, 2026", 39, 97)]
            if let amount { tokens.append((amount, 350, 379)) }
            tokens += [("1,905.06", 460, 498), ("Paid", 535, 565), ("Bakery", 580, 620)]
            return Self.makeRow(y: 690, tokens: tokens)
        }
        let missing = [header, payment("Feb", amount: nil), payment("Mar", amount: nil)]
        #expect(StatementPDFParser.parse(rows: missing) == nil)
        let mixed = missing + [payment("Apr", amount: "6.40"), payment("May", amount: "6.40")]
        let statement = try #require(StatementPDFParser.parse(rows: mixed))
        #expect(statement.transactions.map(\.amount) == [6.40, 6.40])
    }

    @Test func scannedMinusRequiresMatchingReadingAndVisibleDash() {
        // Intel macOS 15 returned these readings for the debit at 220 DPI.
        let readings: [(String, Float)] = [("6.40", 1), ("-6.40", 0.5), ("-640", 0.3)]
        let box = CGRect(x: 0, y: 0, width: 1, height: 1)
        func image(_ text: String) -> CGImage {
            Self.rasterImage(width: 150, height: 50, fontSize: 30, spans: [(10, 14, text)])
        }
        let debit = image("-6.40")
        #expect(DocumentOCR.hasVerifiedMinus(readings, in: debit, box: box))
        // Apple silicon macOS 26 put a space after the minus in the March Spotify charge.
        let separated: [(String, Float)] = [("- 10.99", 1), ("-10.99", 1), ("- 1099", 0.5)]
        #expect(DocumentOCR.hasVerifiedMinus(separated, in: image("-10.99"), box: box))
        #expect(!DocumentOCR.hasVerifiedMinus(separated, in: image("10.99"), box: box))
        #expect(!DocumentOCR.hasVerifiedMinus(separated, in: image("+10.99"), box: box))
        #expect(DocumentOCR.hasVerifiedMinus([("6,40", 1), ("−6,40", 0.5)], in: image("−6,40"), box: box))
        for text in ["6.40", "+6.40", "_6.40", "-    6.40", ""] {
            #expect(!DocumentOCR.hasVerifiedMinus(readings, in: image(text), box: box))
        }
        for alternatives: [(String, Float)] in [
            [("6.40", 1)], [("6.40", 1), ("-6.41", 0.5)], [("6.40", 1), ("-6.40", 0.1)],
            [("6.40", 1), ("-6.40", 0.5), ("+6.40", 0.3)], [("640", 1), ("-640", 0.5)],
            [("+ 6.40", 1), ("-6.40", 1)], [("Store - 6.40", 1), ("-6.40", 1)],
        ] {
            #expect(!DocumentOCR.hasVerifiedMinus(alternatives, in: debit, box: box))
        }
    }

    @Test func scannedMinusOnlyAffectsTheSelectedAmountInASignedStatement() throws {
        let header = Self.makeRow(y: 740, tokens: [
            ("Date", 40, 70), ("Description", 130, 200), ("Amount", 350, 390), ("Balance", 470, 510),
        ])
        let debit = Self.makeRow(y: 700, tokens: [
            ("Feb 19, 2026", 40, 100), ("Store", 130, 170), ("-2.50", 350, 390),
        ])
        func purchase(verified: String, credit: Bool = false) -> StatementPDFParser.PositionedRow {
            var tokens: [(String, Double, Double)] = [
                ("Feb 20, 2026", 40, 100), ("Bakery", 130, 170), ("6.40", 350, 390),
            ]
            if credit { tokens.append(("CR", 395, 410)) }
            tokens.append(("105.06", 470, 510))
            return Self.makeRow(y: 660, tokens: tokens, verifiedMinusOn: verified)
        }
        let bakery = purchase(verified: "6.40")
        #expect(StatementPDFParser.parse(rows: [header, bakery]) == nil)
        let statement = try #require(StatementPDFParser.parse(rows: [
            header, debit, bakery, purchase(verified: "105.06"), purchase(verified: "6.40", credit: true),
        ]))
        #expect(statement.transactions.map(\.direction) == [.debit, .debit, .credit, .credit])

        let split = Self.makeRow(y: 740, tokens: [
            ("Date", 40, 70), ("Description", 130, 200), ("Debit", 260, 300),
            ("Credit", 350, 390), ("Balance", 470, 510),
        ])
        let separateColumns = try #require(StatementPDFParser.parse(rows: [split, bakery]))
        #expect(separateColumns.transactions.map(\.direction) == [.credit])
    }

    @Test func scannedStatementUsesOnlyTiedSingleLetterReadings() {
        // The three Vision candidates for the February payment on Intel macOS 15.
        let readings: [(String, Float)] = [("Spotity", 0.5), ("Spotify", 0.5), ("Spotty", 0.3)]
        #expect(DocumentOCR.tiedWordAlternative(readings) == "Spotify")
        #expect(DocumentOCR.tiedWordAlternative([("Spotity", 0.5), ("Spotify", 0.3)]) == nil)
        #expect(DocumentOCR.tiedWordAlternative([("Spotity", 0.5), ("Spotify", 0.5), ("Spotty", 0.5)]) == nil)
        for word in ["Spotter", "Spotify Premium", "Spotit1", "Spotit!", "Spotity"] {
            #expect(DocumentOCR.tiedWordAlternative([("Spotity", 0.5), (word, 0.5)]) == nil)
        }
    }

    @Test func scannedStatementRequiresTwoIndependentMatchingDebitsToResolveATie() throws {
        typealias Row = StatementPDFParser.PositionedRow
        func charge(
            _ month: String, _ name: String, amount: String = "-10.99", currency: String = "EUR",
            page: Int = 1, alternative: String? = nil
        ) -> Row {
            Self.makeRow(y: 600, tokens: [
                ("\(month) 15, 2026", 40, 100), (name, 130, 170), ("\(amount) \(currency)", 350, 420),
            ], page: page, alternatives: alternative.map { [name: $0] } ?? [:])
        }

        let january = charge("Jan", "Spotify", alternative: "Spotity")
        let february = charge("Feb", "Spotity", alternative: "Spotify")
        let march = charge("Mar", "Spotify", alternative: "Spotity")
        let result = try #require(StatementPDFParser.parse(rows: [january, february, march]))
        #expect(result.transactions.map(\.rawDescription) == ["Spotify", "Spotify", "Spotify"])

        let controls = [
            [january, february],
            [january, february, january],
            [january, february, charge("Feb", "Spotify")],
            [january, february, charge("Mar", "Spotify", amount: "+10.99")],
            [january, february, charge("Mar", "Spotify", amount: "-11.99")],
            [january, february, charge("Mar", "Spotify", currency: "USD")],
            [january, february, charge("Mar", "Spotify", page: 2)],
            [january, february, march, charge("Apr", "Spotity")],
            [january, charge("Feb", "Spotity"), march],
            [january, charge("Feb", "Spotity", amount: "+10.99", alternative: "Spotify"), march],
        ]
        for rows in controls {
            let parsed = try #require(StatementPDFParser.parse(rows: rows))
            #expect(parsed.transactions.map(\.rawDescription) == rows.map { $0.tokens[1].text })
        }
    }

    // MARK: - Standalone PNG & JPEG Receipt Images

    @Test func standalonePNGAndJPEGImagesAreRecognizedByVisionOCR() async throws {
        let img = Self.rasterImage(width: 900, height: 600, fontSize: 30, spans: [
            (60, 480, "Fernhill Water"),
            (60, 400, "Receipt for July 2026"),
            (60, 320, "Amount paid: 38.20 EUR"),
        ])
        let pngData = Self.encodeImage(img, type: .png)
        let jpgData = Self.encodeImage(img, type: .jpeg)

        #expect(DocumentOCR.looksLikeImage(pngData))
        #expect(DocumentOCR.looksLikeImage(jpgData))
        #expect(!DocumentOCR.looksLikeImage(Data("not an image".utf8)))

        let calls = ImportFilesTests.Calls()
        let reader = ImportFileReader(
            extractDocument: { doc in
                calls.add(doc)
                return [ImportFilesTests.evidence()]
            },
            recognizeImage: { data in DocumentOCR.recognizeImage(data) }
        )

        let pngRead = await reader.read(pngData, name: "receipt.png", fileDate: nil, url: nil)
        #expect(pngRead.outcome == .found)
        let pngItem = try #require(pngRead.evidence.first)
        #expect(pngItem.file?.kind == .image)
        #expect(pngItem.file?.name == "receipt.png")

        let jpgRead = await reader.read(jpgData, name: "receipt.jpg", fileDate: nil, url: nil)
        #expect(jpgRead.outcome == .found)
        let jpgItem = try #require(jpgRead.evidence.first)
        #expect(jpgItem.file?.kind == .image)

        #expect(calls.documents.count == 2)
        #expect(calls.documents.allSatisfy { $0.text.localizedCaseInsensitiveContains("Fernhill Water") })
    }

    // MARK: - Email Scanned PDF Attachment Fallback

    @Test func emailPDFTextFallsBackToOCRWhenAttachmentHasNoTextLayer() throws {
        let img = Self.rasterImage(width: 900, height: 600, fontSize: 28, spans: [
            (60, 480, "Loomwise Invoice"),
            (60, 400, "Monthly Plan 9.99 EUR"),
        ])
        let pdfData = Self.scannedPDF(pages: [img])
        let text = try #require(MailReader.pdfText(pdfData))
        #expect(text.localizedCaseInsensitiveContains("Loomwise"))
        #expect(text.contains("9.99"))
    }

    // MARK: - Dark-Mode SaaS Billing History Screenshot (Sidebar + Paid Pills)

    @Test func darkModeBillingHistoryScreenshotParsesWithoutLLMAndBuildsSubscription() async throws {
        try await checkBillingHistory(modes: DocumentOCR.RecognitionMode.allCases)
    }

    @Test func fastVisionReadsDarkBillingHistoryWithoutLLM() async throws {
        try await checkBillingHistory(modes: [.cpuFast])
    }

    private func checkBillingHistory(modes: [DocumentOCR.RecognitionMode]) async throws {
        let image = Self.rasterImage(width: 1400, height: 900, dark: true, spans: [
            (460, 820, "Transaction history"),
            // Sidebar tokens far to the left on the same Y-lines (must be stripped by X-gap)
            (60, 720, "Account"),
            (60, 640, "Usage"),
            (60, 560, "Billing"),
            (60, 480, "Appearance"),
            (60, 400, "Notifications"),
            // Billing history rows (ChatGPT Plus → upgraded to ChatGPT Pro 100)
            (460, 720, "ChatGPT Pro 100"), (760, 720, "11/25/2026"), (940, 720, "Paid"), (1040, 720, "$122.00"), (1190, 720, "Expense this"),
            (460, 640, "ChatGPT Pro 100"), (760, 640, "10/25/2026"), (940, 640, "Paid"), (1040, 640, "$122.00"), (1190, 640, "Expense this"),
            (460, 560, "ChatGPT Pro 100"), (760, 560, "9/25/2026"),  (940, 560, "Paid"), (1040, 560, "$122.00"), (1190, 560, "Expense this"),
            (460, 480, "ChatGPT Plus"),    (760, 480, "8/25/2026"),  (940, 480, "Paid"), (1040, 480, "$24.40"),  (1190, 480, "Expense this"),
            (460, 400, "ChatGPT Plus"),    (760, 400, "7/25/2026"),  (940, 400, "Paid"), (1040, 400, "$24.40"),  (1190, 400, "Expense this"),
        ])
        let pngData = Self.encodeImage(image, type: .png)

        let catalog = ServiceCatalog(services: [
            .init(name: "ChatGPT", category: "AI tools", website: "chatgpt.com"),
        ])
        let llmCalls = ImportFilesTests.Calls()
        let reader = ImportFileReader(
            extractDocument: { doc in
                llmCalls.add(doc)
                return []
            },
            catalog: catalog,
            recognizeImage: { data in DocumentOCR.recognizeImage(data, modes: modes) }
        )

        let read = await reader.read(pngData, name: "billing.png", fileDate: nil, url: nil)
        #expect(read.outcome == .found)
        #expect(llmCalls.documents.isEmpty)
        #expect(read.evidence.count == 5)
        #expect(read.evidence.allSatisfy { $0.kind == .charge && $0.file?.kind == .image && $0.currency == "USD" })
        let payments = read.evidence.sorted { $0.date < $1.date }
        let dates = (7...11).compactMap { StatementCSVParser.makeDate(year: 2026, month: $0, day: 25) }
        #expect(payments.map(\.date) == dates)
        #expect(payments.compactMap(\.amount) == [24.40, 24.40, 122, 122, 122])

        let asOf = try #require(StatementCSVParser.makeDate(year: 2026, month: 12, day: 6))
        let ledger = SubscriptionLedger.build(from: read.evidence, asOf: asOf)
        #expect(ledger.candidates.count == 1)
        let chatgpt = try #require(ledger.candidates.first)
        #expect(chatgpt.evidence.count == 5)
        #expect(chatgpt.merchant.name == "ChatGPT")
        #expect(chatgpt.merchant.domain == "chatgpt.com")
        #expect(chatgpt.cycle == .monthly)
        #expect(chatgpt.price == Decimal(string: "122.00"))
        #expect(chatgpt.currency == "USD")
    }

    @Test func fastVisionDistinguishesDayFirstDatesFromNumericInvoiceIDs() throws {
        let image = Self.rasterImage(width: 980, height: 470, fontSize: 26, dark: true, spans: [
            (60, 410, "Billing history"),
            (60, 330, "Studio Plan"), (340, 330, "25/10/2026"), (595, 330, "$19.00"), (800, 330, "Paid"),
            (60, 260, "Studio Plan"), (340, 260, "25/09/2026"), (595, 260, "$19.00"), (800, 260, "Paid"),
            (60, 190, "Invoice"),     (340, 190, "1112512026"), (595, 190, "$90.00"), (800, 190, "Paid"),
            (60, 120, "Invoice"),     (340, 120, "1012512026"), (595, 120, "$90.00"), (800, 120, "Paid"),
        ])
        let data = Self.encodeImage(image, type: .png)
        let page = try #require(DocumentOCR.recognizeImage(data, modes: [.cpuFast]))
        #expect(page.text.contains("1112512026"))
        #expect(page.text.contains("1012512026"))
        let statement = try #require(StatementPDFParser.parse(rows: page.rows))
        let dates = [10, 9].compactMap { StatementCSVParser.makeDate(year: 2026, month: $0, day: 25) }
        #expect(statement.transactions.map(\.date) == dates)
        #expect(statement.transactions.map(\.amount) == [19, 19])
    }

    @Test func dateRepairRequiresVisibleSlashesAndAnUnambiguousCalendarDate() {
        #expect(DocumentOCR.restoringDateSlashes(in: "1112512026") { [2, 5].contains($0) } == "11/25/2026")
        #expect(DocumentOCR.restoringDateSlashes(in: "912512026") { [1, 4].contains($0) } == "9/25/2026")
        #expect(DocumentOCR.restoringDateSlashes(in: "25110/2026") { $0 == 2 } == "25/10/2026")
        #expect(DocumentOCR.restoringDateSlashes(in: "1112512026") { $0 == 2 } == "1112512026")
        for word in ["1111212026", "0213112026", "0012512026", "ID1112512026", "11125120260"] {
            #expect(DocumentOCR.restoringDateSlashes(in: word) { [2, 5].contains($0) } == word)
        }
    }

    @Test func dateFirstBillingPortalIgnoresSidebarAndUsesFragmentURLDomain() async throws {
        // Mimics a Date-first portal ("Date | Total | Status | Actions") with a left settings
        // sidebar, a fragment URL ("claude.ai/new#settings/billing"), and OCR-glitched "Download PDFI".
        let rows: [StatementPDFParser.PositionedRow] = [
            Self.makeRow(y: 340, tokens: [("claude.ai/new#settings/billing", 80, 160)]),
            Self.makeRow(y: 298, tokens: [("Search", 124, 143), ("Date", 196, 210), ("Total", 334, 348), ("Status", 358, 375), ("Actions", 409, 428)]),
            Self.makeRow(y: 280, tokens: [("Account", 123, 147), ("Nov", 195, 207), ("29,", 208, 218), ("2026", 219, 233), ("€109.80", 324, 348), ("Paid", 357, 371), ("Download", 409, 434), ("PDF", 435, 447)]),
            Self.makeRow(y: 262, tokens: [("Billing", 124, 140), ("Oct", 196, 207), ("29,", 208, 217), ("2026", 218, 233), ("€109.80", 324, 348), ("Paid", 358, 371), ("Download", 409, 435), ("PDFI", 436, 448)]),
            Self.makeRow(y: 244, tokens: [("Sep", 196, 206), ("30,", 207, 217), ("2026", 217, 233), ("€109.80", 327, 348), ("Paid", 358, 372), ("Download", 409, 435), ("PDF", 436, 448)]),
            Self.makeRow(y: 226, tokens: [("Appearance", 124, 156), ("Aug", 194, 207), ("30,", 208, 218), ("2026", 219, 234), ("€109.80", 324, 348), ("Paid", 357, 371), ("Download", 409, 434), ("PDF", 435, 448)]),
        ]

        let parsed = try #require(StatementPDFParser.parse(rows: rows))
        #expect(parsed.transactions.count == 4)
        #expect(parsed.transactions.allSatisfy { $0.rawDescription == "claude.ai" && $0.amount == Decimal(string: "109.80") && $0.currency == "EUR" && $0.direction == .debit })

        let catalog = ServiceCatalog(services: [
            .init(name: "Claude", category: "AI tools", website: "claude.ai"),
        ])
        let evidence = try await StatementMerchantNormalizer.evidence(
            from: parsed, fileKey: "file:claude-shot", fileName: "claude.png",
            fileKind: .image, sourceURL: nil, catalog: catalog
        )
        #expect(evidence.count == 4)
        #expect(evidence.allSatisfy { $0.merchant.name == "Claude" && $0.merchant.domain == "claude.ai" })
    }

    @Test func appStoreSubscriptionsScreenshotParsesActiveCardsAndIgnoresInactiveAndOptions() async throws {
        // Mimics iOS Settings → Subscriptions (including Vision's "¡Cloud+" glyph glitch,
        // "AI Calorie Tracker by Yazio" + "YAZIO PRO", yearless "Renews 17 December",
        // Inactive expired items, and bottom "Options / Apple One" promo card).
        let rows: [StatementPDFParser.PositionedRow] = [
            Self.makeRow(y: 1150, tokens: [("<", 47, 70), ("Subscriptions", 213, 385)]),
            Self.makeRow(y: 1050, tokens: [("Active", 54, 130), ("Sort", 468, 517)]),
            Self.makeRow(y: 978, tokens: [("Al", 140, 164), ("Calorie", 168, 245), ("Tracker", 248, 336), ("by", 339, 367), ("Yazio", 371, 436)]),
            Self.makeRow(y: 951, tokens: [("YAZIO", 139, 201), ("PRO", 204, 253), ("8,90", 456, 501), ("€", 504, 527), (">", 529, 547)]),
            Self.makeRow(y: 921, tokens: [("Renews", 140, 216), ("17", 219, 242), ("January", 246, 328), ("2027", 332, 387)]),
            Self.makeRow(y: 847, tokens: [("¡Cloud+", 136, 229)]),
            Self.makeRow(y: 816, tokens: [("¡Cloud+", 138, 213), ("with", 216, 262), ("200", 266, 305), ("GB", 309, 341), ("of", 344, 369), ("stora...", 373, 447), ("2,99", 451, 504), ("€", 508, 526), (">", 529, 547)]),
            Self.makeRow(y: 787, tokens: [("Renews", 140, 216), ("17", 219, 244), ("December", 247, 355)]),
            Self.makeRow(y: 709, tokens: [("Strong", 139, 218)]),
            Self.makeRow(y: 682, tokens: [("Strong", 139, 205), ("PRO", 207, 259), ("33,99", 443, 503), ("€", 506, 526), (">", 529, 547)]),
            Self.makeRow(y: 652, tokens: [("Renews", 139, 213), ("30", 216, 248), ("January", 251, 332), ("2027", 335, 393)]),
            // Inactive & Options sections must be ignored
            Self.makeRow(y: 553, tokens: [("Inactive", 53, 145)]),
            Self.makeRow(y: 484, tokens: [("OldApp", 139, 242)]),
            Self.makeRow(y: 454, tokens: [("Premium", 138, 230)]),
            Self.makeRow(y: 427, tokens: [("Expired", 139, 214), ("24", 217, 244), ("November", 247, 359)]),
            Self.makeRow(y: 189, tokens: [("Options", 56, 146)]),
            Self.makeRow(y: 115, tokens: [("Apple", 134, 201), ("One", 204, 255)]),
        ]

        var refComps = DateComponents()
        refComps.calendar = Calendar(identifier: .gregorian)
        refComps.timeZone = .gmt
        refComps.year = 2026; refComps.month = 12; refComps.day = 7
        let refDate = refComps.date!

        let parsed = try #require(SubscriptionListParser.parse(rows: rows, referenceDate: refDate))
        #expect(parsed.channel == .appStore)
        #expect(parsed.items.count == 3)

        #expect(parsed.items[0].merchantName == "Yazio")
        #expect(parsed.items[0].product == "YAZIO PRO")
        #expect(parsed.items[0].amount == Decimal(string: "8.90"))
        #expect(parsed.items[0].currency == "EUR")

        #expect(parsed.items[1].merchantName == "iCloud+")
        #expect(parsed.items[1].amount == Decimal(string: "2.99"))
        #expect(parsed.items[1].currency == "EUR")

        #expect(parsed.items[2].merchantName == "Strong")
        #expect(parsed.items[2].product == "Strong PRO")
        #expect(parsed.items[2].amount == Decimal(string: "33.99"))
        #expect(parsed.items[2].currency == "EUR")

        let catalog = ServiceCatalog(services: [
            .init(name: "iCloud+", category: "Cloud storage", website: "icloud.com"),
        ])
        let evidence = SubscriptionListParser.evidence(
            from: parsed, fileKey: "file:appstore-shot", fileName: "subs.png",
            fileKind: .image, sourceURL: nil, catalog: catalog
        )
        #expect(evidence.count == 3)

        let ledger = SubscriptionLedger.build(from: evidence, asOf: refDate)
        #expect(ledger.candidates.count == 3)
        #expect(ledger.candidates.allSatisfy { $0.status == .active })

        let icloud = try #require(ledger.candidates.first { $0.merchant.domain == "icloud.com" })
        #expect(icloud.merchant.name == "iCloud+")
        #expect(icloud.price == Decimal(string: "2.99"))
        #expect(icloud.currency == "EUR")
        let icloudNext = try #require(icloud.nextCharge)
        var gmt = Calendar(identifier: .gregorian)
        gmt.timeZone = .gmt
        #expect(gmt.dateComponents([.year, .month, .day], from: icloudNext) == DateComponents(year: 2026, month: 12, day: 17))
    }

    @Test func googlePlaySubscriptionsScreenshotDetectsCycleAndChannel() async throws {
        let rows: [StatementPDFParser.PositionedRow] = [
            Self.makeRow(y: 900, tokens: [("Google", 60, 140), ("Play", 145, 200), ("Subscriptions", 210, 360)]),
            Self.makeRow(y: 820, tokens: [("Duolingo", 120, 230)]),
            Self.makeRow(y: 790, tokens: [("Super", 120, 180), ("Duolingo", 185, 280)]),
            Self.makeRow(y: 760, tokens: [("€9.99/mo", 120, 220), ("·", 225, 235), ("Renews", 240, 310), ("Dec", 315, 355), ("22", 360, 385)]),
        ]
        var refComps = DateComponents()
        refComps.calendar = Calendar(identifier: .gregorian)
        refComps.timeZone = .gmt
        refComps.year = 2026; refComps.month = 12; refComps.day = 7
        let parsed = try #require(SubscriptionListParser.parse(rows: rows, referenceDate: refComps.date!))
        #expect(parsed.channel == .googlePlay)
        #expect(parsed.items.count == 1)
        #expect(parsed.items[0].merchantName == "Duolingo")
        #expect(parsed.items[0].amount == Decimal(string: "9.99"))
        #expect(parsed.items[0].currency == "EUR")
        #expect(parsed.items[0].cycle == .monthly)
    }

    @Test func googlePlayWebNextPaymentInlinePriceFormat() async throws {
        let rows: [StatementPDFParser.PositionedRow] = [
            Self.makeRow(y: 1100, tokens: [("Google", 100, 180), ("Play", 185, 240)]),
            Self.makeRow(y: 1000, tokens: [("Payments", 40, 140), ("and", 145, 185), ("subscriptions", 190, 320)]),
            Self.makeRow(y: 920, tokens: [("Payment", 60, 150), ("methods", 155, 245), ("Subscriptions", 290, 420), ("Budget", 470, 540)]),
            Self.makeRow(y: 800, tokens: [("Active", 60, 120)]),
            Self.makeRow(y: 740, tokens: [("Google", 150, 220), ("One", 225, 270)]),
            Self.makeRow(y: 710, tokens: [("Google", 150, 215), ("AI", 220, 240), ("Pro", 245, 280), ("(5", 285, 305), ("TB)", 310, 345)]),
            Self.makeRow(y: 680, tokens: [("Next", 150, 195), ("payment:", 200, 290), ("€21.99", 295, 360), ("on", 365, 390), ("3", 395, 410), ("Jan", 415, 450), ("2027", 455, 505)]),
            Self.makeRow(y: 620, tokens: [("Manage", 420, 500)]),
        ]
        var refComps = DateComponents()
        refComps.calendar = Calendar(identifier: .gregorian)
        refComps.timeZone = .gmt
        refComps.year = 2026; refComps.month = 12; refComps.day = 7
        let refDate = refComps.date!

        let parsed = try #require(SubscriptionListParser.parse(rows: rows, referenceDate: refDate))
        #expect(parsed.channel == .googlePlay)
        #expect(parsed.items.count == 1)
        #expect(parsed.items[0].merchantName == "Google One")
        #expect(parsed.items[0].product == "Google AI Pro (5 TB)")
        #expect(parsed.items[0].amount == Decimal(string: "21.99"))
        #expect(parsed.items[0].currency == "EUR")
        var gmt = Calendar(identifier: .gregorian)
        gmt.timeZone = .gmt
        #expect(gmt.dateComponents([.year, .month, .day], from: parsed.items[0].nextChargeDate) == DateComponents(year: 2027, month: 1, day: 3))

        let catalog = ServiceCatalog(services: [
            .init(name: "Google One", category: "Cloud storage", website: "one.google.com"),
            .init(name: "Google AI Pro", category: "AI tools", website: "gemini.google.com"),
        ])
        let evidence = SubscriptionListParser.evidence(
            from: parsed, fileKey: "file:gplay-shot", fileName: "Google Play.png",
            fileKind: .image, sourceURL: nil, catalog: catalog
        )
        let ledger = SubscriptionLedger.build(from: evidence, asOf: refDate)
        let candidate = try #require(ledger.candidates.first)
        #expect(candidate.status == .active)
        #expect(candidate.price == Decimal(string: "21.99"))
        #expect(candidate.currency == "EUR")
    }

    // MARK: - Dark subscription lists

    // Dim secondary text can disappear when the background is inverted.
    private static func darkSubscriptionList(
        firstPrice: String? = "4,50 €", count: Int = 3, headingGray: CGFloat = 0.57, detailGray: CGFloat = 0.57
    ) -> CGImage {
        let width = 1080, height = 2200
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: 0.11, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateUIFontForLanguage(.system, 40, nil)!
        func line(_ text: String, x: CGFloat = 180, y: CGFloat, gray: CGFloat = 1) {
            let string = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: gray, green: gray, blue: gray, alpha: 1)
            ])
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        line("Subscriptions", x: 400, y: 2050)
        line("Active", x: 100, y: 1900, gray: headingGray)
        let plans: [(String, String?)] = [("Forest Notes", firstPrice), ("River Music", "6,75 €"), ("Ocean Video", "12,99 €")]
        for (index, plan) in plans.prefix(count).enumerated() {
            let y = 1750 - CGFloat(index) * 250
            context.setFillColor(gray: 0.17, alpha: 1)
            context.fill(CGRect(x: 50, y: y - 155, width: 980, height: 245))
            line(plan.0, y: y)
            line("Premium", y: y - 55, gray: detailGray)
            if let price = plan.1 { line(price + " ›", x: 805, y: y - 55, gray: 0.7) }
            line("Renews \(index + 11) March 2031", y: y - 110, gray: detailGray)
        }
        line("Inactive", x: 100, y: 950, gray: 0.57)
        line("Old Reader", y: 840)
        line("Expired 10 March", y: 780, gray: 0.57)
        line("Options", x: 100, y: 570, gray: 0.57)
        line("Bonus Bundle", y: 470)
        line("Try free for one month", y: 415)
        line("Renews 11 May 2031", y: 360)
        return context.makeImage()!
    }

    private func reviewDarkSubscriptions(_ image: CGImage, count: Int) async throws -> [SubscriptionCandidate] {
        let data = Self.encodeImage(image, type: .png)
        let reader = ImportFileReader(
            extractDocument: { _ in
                Issue.record("An active subscription list should not reach the receipt extractor")
                return []
            },
            defaultCurrency: "USD",
            recognizeImage: { DocumentOCR.recognizeImage($0, modes: [.cpuFast]) }
        )
        let read = await reader.read(data, name: "subscriptions.png", fileDate: nil, url: nil)
        #expect(read.outcome == .found)
        #expect(read.evidence.count == count)
        #expect(read.evidence.allSatisfy { $0.channel == .appStore && $0.kind == .upcomingCharge && $0.statedCycle == nil })

        let asOf = try #require(StatementCSVParser.makeDate(year: 2031, month: 3, day: 1))
        let result = SubscriptionLedger.build(from: read.evidence, asOf: asOf)
        let cards = MailFinderPresentation.groups(result.candidates, library: [], addedHere: []).main
            .sorted { ($0.nextCharge ?? .distantPast) < ($1.nextCharge ?? .distantPast) }
        #expect(cards.map(\.merchant.name) == Array(["Forest Notes", "River Music", "Ocean Video"].prefix(count)))
        #expect(cards.allSatisfy { $0.status == .active && $0.cycle == nil })
        #expect(cards.compactMap(\.nextCharge) == (0..<count).compactMap {
            StatementCSVParser.makeDate(year: 2031, month: 3, day: 11 + $0)
        })
        return cards
    }

    @Test func fastVisionReadsActiveRenewalsOnDarkSubscriptionScreen() async throws {
        let cards = try await reviewDarkSubscriptions(Self.darkSubscriptionList(), count: 3)
        #expect(cards.compactMap(\.price) == [4.50, 6.75, 12.99])
        #expect(cards.allSatisfy { $0.currency == "EUR" })
    }

    @Test func euroCorrectionRequiresTwoCrossbars() throws {
        let font = try #require(CTFontCreateUIFontForLanguage(.system, 40, nil))
        for symbol in ["€", "E", "£", "C"] {
            var character = try #require(symbol.utf16.first)
            var glyph = CGGlyph()
            try #require(CTFontGetGlyphsForCharacters(font, &character, &glyph, 1))
            let path = try #require(CTFontCreatePathForGlyph(font, glyph, nil))
            let box = path.boundingBoxOfPath.integral
            let context = try #require(CGContext(
                data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
            ))
            context.translateBy(x: -box.minX, y: -box.minY)
            context.addPath(path)
            context.setFillColor(gray: 0.7, alpha: 1)
            context.fillPath()
            let image = try #require(context.makeImage())
            let detected = DocumentOCR.isEuro(in: image, box: CGRect(x: 0, y: 0, width: 1, height: 1))
            #expect(detected == (symbol == "€"), "Unexpected euro detection for \(symbol)")
        }
    }

    @Test func ambiguousPriceKeepsTheRenewalForReview() throws {
        // An actual letter E must not become a euro sign. The inverted reading
        // may pick up only the promotion below the dim section headings.
        let data = Self.encodeImage(Self.darkSubscriptionList(firstPrice: "4,50 E"), type: .png)
        let page = try #require(DocumentOCR.recognizeImage(data, modes: [.cpuFast]))
        let list = try #require(SubscriptionListParser.parse(rows: page.rows, fallbackCurrency: "USD"))
        #expect(list.items.map(\.merchantName) == ["Forest Notes", "River Music", "Ocean Video"])
        let first = try #require(list.items.first)
        #expect(first.amount == nil)
        #expect(first.currency == nil)
        #expect(first.cycle == nil)
    }

    @Test(arguments: [
        ("4,50 €", 1), ("4,50 E", 1), (nil, 1), ("4,50 E", 3), (nil, 3)
    ] as [(String?, Int)])
    func invertedScreenCannotPromoteOffers(firstPrice: String?, count: Int) async throws {
        // Inversion can preserve Active while hiding Inactive and Options.
        // A visible offer can then replace the only renewal or appear as an extra one.
        let image = Self.darkSubscriptionList(
            firstPrice: firstPrice, count: count, headingGray: 0.66, detailGray: count == 1 ? 0.57 : 0.70
        )
        let cards = try await reviewDarkSubscriptions(image, count: count)
        let first = try #require(cards.first)
        if firstPrice == "4,50 €" {
            #expect(first.price == 4.50)
            #expect(first.currency == "EUR")
        } else {
            #expect(first.price == nil)
            #expect(first.currency == nil)
        }
    }

    @Test func secondReadingMustRespectTheOriginalActiveSection() throws {
        func screen(_ lines: [(Double, String)]) throws -> SubscriptionListParser.ActiveScreen {
            let rows = [(900.0, "Subscriptions"), (800.0, "Active")] + lines
            return try #require(SubscriptionListParser.activeScreen(rows: rows.map { y, text in
                Self.makeRow(y: y, tokens: [(text, 100, 360)])
            }))
        }
        let renewal = [(710.0, "Forest Notes"), (680.0, "Premium"), (650.0, "Renews 11 March 2031")]
        let offer = [(410.0, "Bonus Bundle"), (380.0, "Free trial"), (350.0, "Renews 11 May 2031")]
        let end = [(550.0, "Inactive")]
        let original = try screen(renewal + end)
        let misreadEnd = try screen(renewal + [(550, "¡nactive")])
        let cropped = try screen(renewal)
        let missingEnd = try screen(offer)
        let laterEnd = try screen(renewal + offer + [(240.0, "Options")])
        let recovered = try screen([(710, "Forest Notes"), (680, "Premium 4,50 €"), (650, "Renews 11 March 2031")] + end)
        #expect(!cropped.canReplace(original))
        #expect(!missingEnd.canReplace(original))
        #expect(!laterEnd.canReplace(misreadEnd))
        #expect(!laterEnd.canReplace(original))
        #expect(recovered.canReplace(original))
        #expect(recovered.canReplace(cropped))
    }

    private static func makeRow(
        y: Double, tokens: [(String, Double, Double)], page: Int = 1,
        alternatives: [String: String] = [:], verifiedMinusOn: String? = nil
    ) -> StatementPDFParser.PositionedRow {
        var text = ""
        var positioned: [StatementPDFParser.PositionedToken] = []
        var offset = 0
        for (word, minX, maxX) in tokens {
            if !text.isEmpty { text.append(" "); offset += 1 }
            let len = (word as NSString).length
            positioned.append(.init(
                text: word, minX: minX, maxX: maxX,
                range: NSRange(location: offset, length: len), tiedAlternative: alternatives[word],
                hasVerifiedMinus: word == verifiedMinusOn
            ))
            text.append(word)
            offset += len
        }
        return StatementPDFParser.PositionedRow(
            page: page, y: y,
            minX: tokens.map(\.1).min() ?? 0,
            maxX: tokens.map(\.2).max() ?? 0,
            text: text, tokens: positioned
        )
    }
}
