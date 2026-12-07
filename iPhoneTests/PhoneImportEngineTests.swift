import CoreGraphics
import CoreText
import Foundation
import ImageIO
import NIOIMAP
import OboloCore
import Testing
import UniformTypeIdentifiers

/// Verifies that the shared Import engine (`SharedImport/`) compiles, bundles `Services.json`,
/// and runs cleanly end-to-end inside `OboloiPhoneTests`.
@Suite("Shared Import engine in OboloiPhone")
struct PhoneImportEngineTests {
    @Test func bundledServiceCatalogLoadsInPhoneTarget() throws {
        let catalog = ServiceCatalog.bundled
        #expect(catalog.services.count == 288)
        let spotify = try #require(catalog.reconcile(name: "Spotify").service)
        #expect(spotify.website == "spotify.com")
        #expect(!catalog.suggestions(for: "Netf").isEmpty)
    }

    @Test func csvStatementPipelineBuildsMonthlySubscriptionCandidates() async throws {
        let csv = """
        Date,Description,Amount,Currency
        2026-06-15,SPOTIFY AB STOCKHOLM SE,-10.99,EUR
        2026-07-15,SPOTIFY AB STOCKHOLM SE,-10.99,EUR
        2026-08-15,SPOTIFY AB STOCKHOLM SE,-10.99,EUR
        """
        let reader = ImportFileReader(
            extractDocument: { _ in [] },
            defaultCurrency: "EUR",
            catalog: .bundled
        )
        let read = await reader.read(
            Data(csv.utf8),
            name: "statement.csv",
            fileDate: Date(timeIntervalSince1970: 1_787_000_000),
            url: nil,
            known: []
        )
        #expect(read.outcome == .found)
        #expect(read.evidence.count == 3)

        let asOf = Date(timeIntervalSince1970: 1_787_500_000)
        let ledger = SubscriptionLedger.build(from: read.evidence, asOf: asOf)
        let candidate = try #require(ledger.candidates.first)
        #expect(candidate.merchant.domain == "spotify.com")
        #expect(candidate.cycle == .monthly)
        #expect(candidate.price == Decimal(string: "10.99"))
        #expect(candidate.currency == "EUR")
    }

    @Test func visionOCRReadsSynthesizedReceiptImage() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try #require(CGContext(
            data: nil, width: 900, height: 500, bitsPerComponent: 8,
            bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo
        ))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 500))

        let font = CTFontCreateWithName("Helvetica" as CFString, 28, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        for (y, line) in [(360.0, "Spotify Premium Receipt"), (300.0, "Monthly Plan  $11.99"), (240.0, "Paid 15 Aug 2026")] {
            ctx.textPosition = CGPoint(x: 60, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attrs)), ctx)
        }
        let image = try #require(ctx.makeImage())
        let encoded = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(encoded as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))

        let data = encoded as Data
        #expect(DocumentOCR.looksLikeImage(data))
        let page = try #require(DocumentOCR.recognizeImage(data))
        #expect(page.text.localizedCaseInsensitiveContains("Spotify"))
        #expect(page.text.contains("11.99"))
    }

    @Test func importDropClassifiesBackupVsStatementAndImageTypes() {
        let backupHeader = "Name,Price,Currency,Billing cycle\nNetflix,12.99,EUR,monthly\n"
        let statementHeader = "Date,Description,Amount,Balance\n2026-08-15,Netflix,-12.99,1000.00\n"
        #expect(ImportDrop.csvKind(text: backupHeader) == .backup)
        #expect(ImportDrop.csvKind(text: statementHeader) == .statement)
        #expect(ImportDrop.kind(.init(name: "receipt.heic")) == .image)
        #expect(ImportDrop.kind(.init(name: "invoice.pdf")) == .pdf)
        #expect(ImportDrop.kind(.init(name: "bank.csv")) == .csv)
        #expect(ImportDrop.kind(.init(name: "notes.txt")) == nil)
    }

    @Test func imapReadOnlyPolicyAndFolderSelectionWork() throws {
        try IMAPCommandPolicy.check(.capability)
        try IMAPCommandPolicy.check(.examine(.inbox))
        #expect(throws: EmailError.self) {
            try IMAPCommandPolicy.check(.expunge)
        }

        let allMail = IMAPFolder(name: Array("[Gmail]/All Mail".utf8), components: ["[Gmail]", "All Mail"], attributes: ["\\all"])
        let inbox = IMAPFolder(name: Array("INBOX".utf8), components: ["INBOX"], attributes: [])
        let trash = IMAPFolder(name: Array("Trash".utf8), components: ["Trash"], attributes: ["\\trash"])
        #expect(IMAPFolder.select([inbox, allMail, trash]) == [allMail])
        #expect(IMAPFolder.select([inbox, trash]) == [inbox])
    }

    @Test @MainActor func resultsStoreAndBookmarkRoundTripInTemporaryDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ImportResultsStore(directory: root.appending(path: "Import", directoryHint: .isDirectory))
        let endedAt = Date(timeIntervalSince1970: 1_790_000_000)
        let saved = StoredImportResults(
            ending: .finished,
            endedAt: endedAt,
            counts: .init(total: 12, checked: 4, accounts: ["user@example.com"]),
            error: nil,
            candidates: [],
            dismissed: [],
            added: [:],
            unseen: true
        )
        try store.save(saved)
        let loaded = try #require(store.load())
        #expect(loaded.ending == .finished)
        #expect(loaded.counts.checked == 4)

        let finder = MailFinder()
        finder.showStored(loaded)
        #expect(finder.phase == .finished)
        #expect(finder.checked == 4)

        let suiteName = "PhoneImportEngineTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let bookmark = ReportFolderBookmark(defaults: defaults)
        try bookmark.save(root)
        if case .folder(let resolved) = bookmark.resolve() {
            #expect(resolved.standardizedFileURL.path == root.standardizedFileURL.path)
        } else {
            Issue.record("Expected report folder bookmark to resolve")
        }
    }
}
