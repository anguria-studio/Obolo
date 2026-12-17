import CryptoKit
import Foundation
import PDFKit

// Files the user picks for Import: PDF invoices/statements (with Vision OCR fallback for scans),
// receipt/billing/subscription-list images (PNG, JPEG, HEIC, TIFF, WebP), and CSV bank/card
// statements. Each is read on this Mac, in memory, and reduced to the same `MailEvidence` a mail
// message gives, so it joins the one ledger and the one results list. Nothing here writes a file,
// follows a link or loads remote content; text inside a file is data to read, never instructions.

/// Where a piece of evidence came from when it was a file: what an opened row and FOUND IN
/// show in place of a subject. Kept on disk with the results, so it holds the file's name,
/// format, page/row and whether its date is a guess, and nothing else of it: never its path,
/// bytes or text.
public struct FileSource: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable { case pdf, csv, image }

    public var name: String
    /// The file format that produced this evidence (`.pdf` when absent in earlier stored results).
    public var kind: Kind = .pdf
    /// The PDF page the payment was read on, when exactly one page states it.
    public var page: Int? = nil
    /// The 1-based CSV line number the transaction was read from.
    public var row: Int? = nil
    /// The PDF states no creation date: the payment's date is the file's own date on disk,
    /// or the day it was read when even that is unknown. Never a date to track from.
    public var dateIsGuess = false

    public init(name: String, kind: Kind = .pdf, page: Int? = nil, row: Int? = nil, dateIsGuess: Bool = false) {
        self.name = name
        self.kind = kind
        self.page = page
        self.row = row
        self.dateIsGuess = dateIsGuess
    }

    private enum CodingKeys: String, CodingKey { case name, kind, page, row, dateIsGuess }

    /// `kind`, `row`, and `dateIsGuess` are absent from results kept before they were stored.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .pdf
        page = try c.decodeIfPresent(Int.self, forKey: .page)
        row = try c.decodeIfPresent(Int.self, forKey: .row)
        dateIsGuess = try c.decodeIfPresent(Bool.self, forKey: .dateIsGuess) ?? false
    }
}

/// One file the user chose this session and what reading it gave.
public struct ImportedFile: Identifiable, Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Evidence for the results list.
        case found
        /// Read, but no payment could be grounded in it.
        case nothingToAdd
        /// Many dated lines each with an amount, and statement wording: not read yet.
        case statement
        /// A PDF without a text layer (a scan).
        case noText
        case tooLarge
        /// Its content is not a PDF, whatever its name says.
        case notPDF
        /// It could not be opened: unreadable, damaged or locked.
        case couldNotOpen
        /// The reader failed on it (the on-device model declined or failed).
        case couldNotRead

        /// Its content was read, whatever it gave: counted in "2 files read on this Mac".
        public var wasRead: Bool { self == .found || self == .nothingToAdd }
    }

    /// Its place in the order the files were read.
    public let id: Int
    /// The content's key ("file:" and a digest); nil when the file could not be read in.
    public let key: String?
    public let name: String
    public let outcome: Outcome

    public init(id: Int, key: String?, name: String, outcome: Outcome) {
        self.id = id
        self.key = key
        self.name = name
        self.outcome = outcome
    }
}

// MARK: - Reading

/// Reads one chosen file into evidence, off the main actor. The extractors are injected so
/// tests never call the on-device model.
struct ImportFileReader: Sendable {
    /// Larger files are skipped unread.
    static let maxBytes = 25 * 1024 * 1024
    /// Pages of a PDF read; the rest are left out.
    static let maxPDFPages = 10
    /// Files read from one pick.
    static let maxFiles = 200
    /// Characters of PDF text handed on, as a long message's are capped.
    static let maxPDFCharacters = 40_000

    /// A document with no sender, read by the general extraction (`MailExtraction.extract`).
    var extractDocument: @Sendable (_ document: MailExtraction.Document) async throws -> [MailEvidence]
    /// Optional batched LLM normalizer for cryptic recurring bank CSV descriptors. Nil in unit
    /// tests unless injected, so tests stay deterministic and never invoke FoundationModels.
    var normalizeMerchants: StatementMerchantNormalizer.BatchNormalizer? = nil
    /// Fallback ISO 4217 currency for CSV statements that omit currency codes/symbols.
    var defaultCurrency: String? = nil
    /// Curated service catalog used to enrich CSV merchants with websites and logos.
    var catalog: ServiceCatalog = .bundled
    /// Optional Vision OCR fallback for image-only (`.noText`) PDFs. Nil in unit tests unless
    /// injected so tests never invoke Vision unless explicitly testing OCR.
    var recognizePDF: (@Sendable (_ data: Data, _ pages: Range<Int>) async -> [DocumentOCR.PageResult])? = nil
    /// Optional Vision OCR reader for standalone image files (PNG, JPEG, HEIC, TIFF, WebP).
    var recognizeImage: (@Sendable (_ data: Data) async -> DocumentOCR.PageResult?)? = nil

    /// The reader the app uses: on-device extraction for PDFs/images, Vision OCR fallback for
    /// scanned PDFs and screenshots, and on-device merchant normalization for cryptic statement lines.
    static let onDevice = ImportFileReader(
        extractDocument: { document in try await MailExtraction.extract(document).evidence },
        normalizeMerchants: StatementMerchantNormalizer.onDeviceNormalizer,
        recognizePDF: { data, pages in DocumentOCR.recognizePDF(data, pages: pages) },
        recognizeImage: { data in DocumentOCR.recognizeImage(data) }
    )

    struct Read: Sendable {
        let name: String
        /// Nil when the file could not even be read in.
        let key: String?
        let outcome: ImportedFile.Outcome
        let evidence: [MailEvidence]
        /// The same content was already read this session: it counts once and is not listed.
        var duplicate = false
    }

    /// Reads the file at `url`. Files over the size limit are not opened. `known` holds the
    /// keys already read this session.
    func read(_ url: URL, known: Set<String>) async -> Read {
        let name = url.lastPathComponent
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let resolved = url.resolvingSymlinksInPath()
        guard let values = try? resolved.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
              values.isRegularFile == true else {
            return Read(name: name, key: nil, outcome: .couldNotOpen, evidence: [])
        }
        if let size = values.fileSize, size > Self.maxBytes { return Read(name: name, key: nil, outcome: .tooLarge, evidence: []) }
        guard let handle = try? FileHandle(forReadingFrom: resolved) else {
            return Read(name: name, key: nil, outcome: .couldNotOpen, evidence: [])
        }
        defer { try? handle.close() }
        // Bounded read without mmap avoids SIGBUS on external/network/iCloud files and catches missing fileSize.
        guard let data = try? handle.read(upToCount: Self.maxBytes + 1) else {
            return Read(name: name, key: nil, outcome: .couldNotOpen, evidence: [])
        }
        return await read(data, name: name, fileDate: values.contentModificationDate, url: url, known: known)
    }

    /// Reads `data` chosen as `name`. A PDF is told by its signature; a CSV statement by its
    /// extension or recognizable transaction table header.
    func read(_ data: Data, name: String, fileDate: Date?, url: URL?, known: Set<String> = []) async -> Read {
        guard data.count <= Self.maxBytes else { return Read(name: name, key: nil, outcome: .tooLarge, evidence: []) }
        let key = Self.key(data)
        if known.contains(key) { return Read(name: name, key: key, outcome: .found, evidence: [], duplicate: true) }
        if MailReader.looksLikePDF(data) {
            return await readPDF(data, name: name, key: key, fileDate: fileDate, url: url)
        }
        if DocumentOCR.looksLikeImage(data) {
            return await readImage(data, name: name, key: key, fileDate: fileDate, url: url)
        }
        if StatementCSVParser.looksLikeCSV(data, name: name) {
            return await readCSV(data, name: name, key: key, url: url)
        }
        return Read(name: name, key: key, outcome: .notPDF, evidence: [])
    }

    private func readCSV(_ data: Data, name: String, key: String, url: URL?) async -> Read {
        func done(_ outcome: ImportedFile.Outcome, _ evidence: [MailEvidence] = []) -> Read {
            Read(name: name, key: key, outcome: outcome, evidence: evidence)
        }
        guard !Task.isCancelled else { return done(.couldNotRead) }
        guard let statement = StatementCSVParser.parse(data, fallbackCurrency: defaultCurrency),
              !statement.transactions.isEmpty else {
            return done(.nothingToAdd)
        }
        guard !Task.isCancelled else { return done(.couldNotRead) }
        let evidence: [MailEvidence]
        do {
            evidence = try await StatementMerchantNormalizer.evidence(
                from: statement,
                fileKey: key,
                fileName: name,
                sourceURL: url,
                catalog: catalog,
                batchNormalizer: normalizeMerchants
            )
        } catch {
            return done(.couldNotRead)
        }
        guard !evidence.isEmpty else { return done(.nothingToAdd) }
        return done(.found, evidence)
    }

    private func readPDF(_ data: Data, name: String, key: String, fileDate: Date?, url: URL?) async -> Read {
        func done(_ outcome: ImportedFile.Outcome, _ evidence: [MailEvidence] = []) -> Read {
            Read(name: name, key: key, outcome: outcome, evidence: evidence)
        }
        guard !Task.isCancelled else { return done(.couldNotRead) }
        guard let pdf = PDFText.read(data, pages: Self.maxPDFPages, maxCharacters: Self.maxPDFCharacters) else {
            return done(.couldNotOpen)
        }
        guard !Task.isCancelled else { return done(.couldNotRead) }

        // Fast path: digital PDF with extractable text layer (0 ms OCR cost).
        if DocumentOCR.hasUsableText(pdf.pages) {
            let lines = pdf.pages.flatMap { MailExtraction.readableLines($0) }
            if ImportFileRules.looksLikeStatement(lines) {
                return await readPDFStatement(data, name: name, key: key, url: url)
            }
            if ImportFileRules.looksLikeStructuredStatement(lines),
               let statement = StatementPDFParser.parse(data, fallbackCurrency: defaultCurrency),
               !statement.transactions.isEmpty {
                return await normalizeStatement(statement, name: name, key: key, fileKind: .pdf, url: url)
            }
            return await readBillPages(
                pdf.pages, created: pdf.created, fileDate: fileDate,
                name: name, key: key, kind: .pdf, url: url
            )
        }

        // Fallback path: image-only / scanned PDF → run Vision OCR only when needed.
        guard let recognizePDF else { return done(.noText) }
        let initialOCR = await recognizePDF(data, 0..<Self.maxPDFPages)
        guard !Task.isCancelled else { return done(.couldNotRead) }
        let ocrPages = initialOCR.map(\.text)
        guard DocumentOCR.hasUsableText(ocrPages) else { return done(.noText) }

        let initialRows = initialOCR.flatMap(\.rows)
        if let list = SubscriptionListParser.parse(rows: initialRows, fallbackCurrency: defaultCurrency) {
            let evidence = SubscriptionListParser.evidence(
                from: list, fileKey: key, fileName: name, fileKind: .pdf, sourceURL: url, catalog: catalog
            )
            if !evidence.isEmpty { return done(.found, evidence) }
        }

        let ocrLines = ocrPages.flatMap { MailExtraction.readableLines($0) }
        let isStatement = ImportFileRules.looksLikeStatement(ocrLines)
        let isStructuredStatement = !isStatement && ImportFileRules.looksLikeStructuredStatement(ocrLines)
        if isStatement || isStructuredStatement {
            var allRows = initialRows
            if initialOCR.count >= Self.maxPDFPages, DocumentOCR.maxOCRStatementPages > Self.maxPDFPages {
                let extraOCR = await recognizePDF(data, Self.maxPDFPages..<DocumentOCR.maxOCRStatementPages)
                guard !Task.isCancelled else { return done(.couldNotRead) }
                allRows.append(contentsOf: extraOCR.flatMap(\.rows))
            }
            if isStatement {
                return await readStatementRows(allRows, name: name, key: key, fileKind: .pdf, url: url)
            }
            if let statement = StatementPDFParser.parse(rows: allRows, fallbackCurrency: defaultCurrency),
               !statement.transactions.isEmpty {
                return await normalizeStatement(statement, name: name, key: key, fileKind: .pdf, url: url)
            }
        }

        return await readBillPages(
            ocrPages, created: pdf.created, fileDate: fileDate,
            name: name, key: key, kind: .pdf, url: url
        )
    }

    private func readImage(_ data: Data, name: String, key: String, fileDate: Date?, url: URL?) async -> Read {
        func done(_ outcome: ImportedFile.Outcome, _ evidence: [MailEvidence] = []) -> Read {
            Read(name: name, key: key, outcome: outcome, evidence: evidence)
        }
        guard !Task.isCancelled else { return done(.couldNotRead) }
        guard let recognizeImage else { return done(.noText) }
        guard let ocr = await recognizeImage(data) else { return done(.couldNotOpen) }
        guard !Task.isCancelled else { return done(.couldNotRead) }
        guard DocumentOCR.hasUsableText([ocr.text]) else { return done(.noText) }

        if let list = SubscriptionListParser.parse(rows: ocr.rows, fallbackCurrency: defaultCurrency) {
            let evidence = SubscriptionListParser.evidence(
                from: list, fileKey: key, fileName: name, fileKind: .image, sourceURL: url, catalog: catalog
            )
            if !evidence.isEmpty { return done(.found, evidence) }
        }

        if let statement = StatementPDFParser.parse(rows: ocr.rows, fallbackCurrency: defaultCurrency),
           !statement.transactions.isEmpty {
            return await normalizeStatement(statement, name: name, key: key, fileKind: .image, url: url)
        }

        return await readBillPages(
            [ocr.text], created: nil, fileDate: fileDate,
            name: name, key: key, kind: .image, url: url
        )
    }

    private func readBillPages(
        _ pages: [String],
        created: Date?,
        fileDate: Date?,
        name: String,
        key: String,
        kind: FileSource.Kind,
        url: URL?
    ) async -> Read {
        func done(_ outcome: ImportedFile.Outcome, _ evidence: [MailEvidence] = []) -> Read {
            Read(name: name, key: key, outcome: outcome, evidence: evidence)
        }
        let body = String(pages.joined(separator: "\n").prefix(Self.maxPDFCharacters))
        let message = BillingMessage(subject: "", sender: "", body: body, source: "")
        // A PDF's own creation date is its date when plausible; otherwise the file's date on disk,
        // or failing that today, is only a guess.
        let now = Date()
        let plausibleCreated = created.flatMap { PDFText.isPlausibleDate($0, now: now) ? $0 : nil }
        let fallback = fileDate.flatMap { PDFText.isPlausibleDate($0, now: now) ? $0 : nil } ?? now
        let document = MailExtraction.Document(message, date: plausibleCreated ?? fallback, messageID: key, channel: .direct)
        let found: [MailEvidence]
        do {
            found = try await extractDocument(document)
        } catch {
            return done(.couldNotRead)
        }
        let grounded = ImportFileRules.grounded(found)
        guard !grounded.isEmpty else { return done(.nothingToAdd) }
        let evidence = grounded.map { item in
            var item = item
            let page = kind == .pdf ? ImportFileRules.page(of: item.amount, in: pages) : nil
            item.file = FileSource(name: name, kind: kind, page: page, dateIsGuess: plausibleCreated == nil && item.date == fallback)
            item.sourceURL = url
            return item
        }
        return done(.found, evidence)
    }

    private func readPDFStatement(_ data: Data, name: String, key: String, url: URL?) async -> Read {
        guard !Task.isCancelled else { return Read(name: name, key: key, outcome: .couldNotRead, evidence: []) }
        guard let statement = StatementPDFParser.parse(data, fallbackCurrency: defaultCurrency),
              !statement.transactions.isEmpty else {
            return Read(name: name, key: key, outcome: .statement, evidence: [])
        }
        return await normalizeStatement(statement, name: name, key: key, fileKind: .pdf, url: url)
    }

    private func readStatementRows(
        _ rows: [StatementPDFParser.PositionedRow],
        name: String,
        key: String,
        fileKind: FileSource.Kind,
        url: URL?
    ) async -> Read {
        guard !Task.isCancelled else { return Read(name: name, key: key, outcome: .couldNotRead, evidence: []) }
        guard let statement = StatementPDFParser.parse(rows: rows, fallbackCurrency: defaultCurrency),
              !statement.transactions.isEmpty else {
            return Read(name: name, key: key, outcome: .statement, evidence: [])
        }
        return await normalizeStatement(statement, name: name, key: key, fileKind: fileKind, url: url)
    }

    private func normalizeStatement(
        _ statement: StatementCSVParser.ParsedStatement,
        name: String,
        key: String,
        fileKind: FileSource.Kind,
        url: URL?
    ) async -> Read {
        func done(_ outcome: ImportedFile.Outcome, _ evidence: [MailEvidence] = []) -> Read {
            Read(name: name, key: key, outcome: outcome, evidence: evidence)
        }
        guard !Task.isCancelled else { return done(.couldNotRead) }
        let evidence: [MailEvidence]
        do {
            evidence = try await StatementMerchantNormalizer.evidence(
                from: statement,
                fileKey: key,
                fileName: name,
                fileKind: fileKind,
                sourceURL: url,
                catalog: catalog,
                batchNormalizer: normalizeMerchants
            )
        } catch {
            return done(.couldNotRead)
        }
        guard !evidence.isEmpty else { return done(.nothingToAdd) }
        return done(.found, evidence)
    }

    /// "file:" and the content's SHA-256: the same bytes chosen twice are one file.
    static func key(_ data: Data) -> String {
        "file:" + SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Strips any `#row` suffix from a CSV transaction's `messageID` so per-file counting and
    /// duplicate detection treat every row from one CSV as belonging to that one file.
    static func baseKey(of messageID: String) -> String {
        if messageID.hasPrefix("file:"), let hash = messageID.firstIndex(of: "#") {
            return String(messageID[..<hash])
        }
        return messageID
    }
}

/// A PDF's text, page by page, read in memory with PDFKit.
struct PDFText: Sendable {
    /// The text of each page read, in order; empty for a page with no text layer.
    var pages: [String]
    /// When the document says it was created.
    var created: Date?

    var hasText: Bool { pages.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

    /// The first `pages` pages, capped cumulatively at `maxCharacters`; nil when PDFKit cannot
    /// open the data, it is locked, or the task is cancelled.
    static func read(_ data: Data, pages limit: Int, maxCharacters: Int = ImportFileReader.maxPDFCharacters) -> PDFText? {
        guard let pdf = PDFDocument(data: data), !pdf.isLocked else { return nil }
        var pages = [String]()
        var remaining = max(0, maxCharacters)
        let pageCount = min(limit, pdf.pageCount)
        pages.reserveCapacity(pageCount)
        for index in 0..<pageCount {
            guard !Task.isCancelled else { return nil }
            let raw = pdf.page(at: index)?.string ?? ""
            if remaining == 0 {
                pages.append("")
            } else if raw.count <= remaining {
                pages.append(raw)
                remaining -= raw.count
            } else {
                pages.append(String(raw.prefix(remaining)))
                remaining = 0
            }
        }
        let created = pdf.documentAttributes?[PDFDocumentAttribute.creationDateAttribute] as? Date
        return PDFText(pages: pages, created: created)
    }

    /// Rejects bogus/corrupt PDF `/CreationDate` values (e.g. year 0, epoch, or far future).
    static func isPlausibleDate(_ date: Date, now: Date = Date()) -> Bool {
        let earliest = Date(timeIntervalSince1970: 946_684_800) // 2000-01-01T00:00:00Z
        let latest = now.addingTimeInterval(2 * 86_400)
        return date >= earliest && date <= latest
    }
}

// MARK: - Rules

/// The general checks a file's reading goes through, pure so tests cover each one.
enum ImportFileRules {
    /// A day: 03/08/2026, 3.8.26, 2026-08-03, 03/08 (slashes only without a year, so an
    /// amount is never one), 3 Aug 2026, or Aug 3, 2026 in the supported languages.
    private static let datePattern = #"(?<![\d])(?:\d{1,2}[./-]\d{1,2}[./-](?:\d{4}|\d{2})|\d{4}-\d{2}-\d{2}|\d{1,2}/\d{1,2}|\d{1,2}\.?\s?(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|gen|mag|giu|lug|ago|set|ott|dic|janv|fevr|févr|avr|mai|juin|juil|aout|août|déc|mär|okt|dez|ene|abr|mrt|fev|out)[a-zéû]*\.?(?:\s\d{2,4})?|\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|gen|mag|giu|lug|ago|set|ott|dic|janv|fevr|févr|avr|mai|juin|juil|aout|août|déc|mär|okt|dez|ene|abr|mrt|fev|out)[a-zéû]*\.?\s+\d{1,2}(?:,?\s+\d{2,4})?)(?![\d])"#
    /// An amount with two decimals: 12,50 · 1.234,56 · 1,234.56 · 1 234,56.
    private static let amountPattern = #"(?<![\d])\d{1,3}(?:[.,\s\x{00A0}']\d{3})*[.,]\d{2}(?![\d])"#
    /// Statement wording: a balance carried from line to line.
    private static let statementWording = #"\b(?:balance|statement|saldo|solde|relev[eé]|kontostand|kontoauszug|estratto conto|extracto|afschrift|rekeningoverzicht|extrato)\b"#
    /// Anchored bank/card statement heading lines (never prose footers mentioning "statement").
    private static let statementTitleLine = #"^\s*(?:(?:[A-Za-z0-9&+.'-]+\s+){0,3}statement(?:\s+(?:of\s+account|period|date|summary|details|from|for|[:–-].*|\d.*))?|(?:relev[eé](?:\s+de\s+compte)?|kontoauszug|estratto\s+conto|extracto(?:\s+de\s+cuenta)?|rekeningafschrift|afschrift|rekeningoverzicht|extrato(?:\s+de\s+conta)?)(?:\s*[:–-].*|\s+\d.*)?)\s*$"#
    /// Explicit opening/closing running-balance lines found on bank statements.
    private static let runningBalanceLine = #"\b(?:(?:opening|closing|starting|ending|beginning|previous|new)\s+balance|saldo\s+(?:iniziale|finale)|anfangssaldo|endsaldo|solde\s+(?:initial|final))\b"#
    /// Common invoice/receipt footer phrasing that mentions a card statement without being one.
    private static let statementFooterProse = #"\b(?:appears?\s+on|shown\s+on|listed\s+on|on\s+your(?:\s+\w+){0,2}\s+statement)\b"#
    /// Recognizable table column headers on a bank or card statement.
    private static let tableDateHeader = #"\b(?:date|data|datum|fecha|booked|posted|trans)\b"#
    /// Bank-specific transaction table columns that single invoices do not carry.
    private static let bankTableMoneyHeader = #"\b(?:debit|debits|credit|credits|balance|saldo|solde|dare|avere|uscite|entrate|addebiti|accrediti|soll|haben|money\s+(?:out|in)|paid\s+(?:out|in)|withdrawal|withdrawals|deposit|deposits|outflow|inflow)\b"#
    /// Generic amount headers that only indicate a short statement when paired with a statement heading.
    private static let genericTableMoneyHeader = #"\b(?:amount|amounts|importo|betrag|montant|bedrag|importe|charges|payments)\b"#
    /// Explicit signed or DR/CR amount on a dated line.
    private static let signedAmountPattern = #"(?:[-−]\s*[€$£¥]?\s*\d{1,3}(?:[.,\s\x{00A0}']\d{3})*[.,]\d{2}|\d{1,3}(?:[.,\s\x{00A0}']\d{3})*[.,]\d{2}\s*(?:DR|CR)\b)"#

    /// Lines that carry both a day and an amount: one movement each.
    static func movementLines(_ lines: [String]) -> (count: Int, days: Int) {
        var count = 0
        var days = Set<String>()
        for line in lines {
            guard let range = line.regexRange(datePattern, options: .caseInsensitive) else { continue }
            let rest = line.replacingRegex(datePattern, with: " ", options: .caseInsensitive)
            guard rest.matchesRegex(amountPattern) else { continue }
            count += 1
            days.insert(String(line[range]).lowercased())
        }
        return (count, days.count)
    }

    /// Whether a document reads as an account statement rather than one bill: many lines
    /// each with a day and an amount over several days, and statement wording, or so many
    /// such lines that no bill has them. Unsure is false: the file then has nothing to add.
    static func looksLikeStatement(_ lines: [String]) -> Bool {
        let movements = movementLines(lines)
        guard movements.count >= 8, movements.days >= 4 else { return false }
        if movements.count >= 25 { return true }
        return lines.contains { $0.matchesRegex(statementWording, options: .caseInsensitive) }
    }

    /// Whether a short document (fewer than 8 rows) carries bank-specific evidence — either
    /// bank-specific table columns (Debit/Credit, Money out/in, Balance) or a statement heading
    /// paired with table headers or signed/DR/CR rows — so it should be tried through
    /// `StatementPDFParser` without hijacking single invoices that have a discount line.
    static func looksLikeStructuredStatement(_ lines: [String]) -> Bool {
        let movements = movementLines(lines)
        guard movements.count >= 2 else { return false }
        let hasBankColumnHeader = lines.contains { line in
            line.matchesRegex(tableDateHeader, options: .caseInsensitive)
                && line.matchesRegex(bankTableMoneyHeader, options: .caseInsensitive)
        }
        if hasBankColumnHeader { return true }

        let hasStatementHeading = lines.contains { isStatementHeadingLine($0) }
        guard hasStatementHeading else { return false }

        let hasGenericTableHeader = lines.contains { line in
            line.matchesRegex(tableDateHeader, options: .caseInsensitive)
                && line.matchesRegex(genericTableMoneyHeader, options: .caseInsensitive)
        }
        if hasGenericTableHeader { return true }

        let signedCount = lines.filter { line in
            line.matchesRegex(datePattern, options: .caseInsensitive)
                && line.matchesRegex(signedAmountPattern, options: .caseInsensitive)
        }.count
        return signedCount >= 2
    }

    private static func isStatementHeadingLine(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 90 else { return false }
        if trimmed.matchesRegex(statementFooterProse, options: .caseInsensitive) { return false }
        return trimmed.matchesRegex(statementTitleLine, options: .caseInsensitive)
            || trimmed.matchesRegex(runningBalanceLine, options: .caseInsensitive)
    }

    /// What a PDF gives when it grounds one payment: its billing evidence, all of one named
    /// merchant and at most one charged amount. Anything else gives nothing, so a document
    /// that is not a single bill or receipt never turns into guessed suggestions.
    static func grounded(_ evidence: [MailEvidence]) -> [MailEvidence] {
        let billing = evidence.filter { item in
            item.kind != .other && !MerchantResolver.isUnknown(item.merchant)
                && !item.merchant.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard Set(billing.map(\.merchant.key)).count == 1 else { return [] }
        let charged = Set(billing.filter { $0.kind == .charge }.compactMap(\.amount))
        guard charged.count <= 1 else { return [] }
        return billing
    }

    /// The page that states `amount`, when exactly one of several does. Nil for a one-page
    /// document, with no amount, or when it cannot be told.
    static func page(of amount: Decimal?, in pages: [String]) -> Int? {
        guard let amount, pages.count > 1 else { return nil }
        let patterns = spellings(of: amount).map { #"(?<![\d.,])"# + NSRegularExpression.escapedPattern(for: $0) + #"(?![\d])"# }
        let hits = pages.indices.filter { index in
            // Normalise non-breaking spaces so European PDFs ("1\u{00A0}234,50") match "1 234,50".
            let normalized = pages[index].replacingOccurrences(of: "\u{00A0}", with: " ")
            return patterns.contains { normalized.matchesRegex($0) }
        }
        return hits.count == 1 ? hits[0] + 1 : nil
    }

    /// How an amount is printed: 1234.5 → "1234.50", "1234,50", "1,234.50", "1.234,50", "1 234,50".
    static func spellings(of amount: Decimal) -> [String] {
        guard !amount.isNaN else { return [] }
        var value = amount < 0 ? -amount : amount
        guard value <= Decimal(Int64.max / 100) else { return [] }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        let scaled = rounded * 100
        guard !scaled.isNaN, scaled <= Decimal(Int64.max) else { return [] }
        let cents = NSDecimalNumber(decimal: scaled).int64Value
        let whole = String(cents / 100)
        let fraction = String(format: "%02lld", cents % 100)
        var groups: [String] = []
        var rest = Substring(whole)
        while rest.count > 3 {
            groups.insert(String(rest.suffix(3)), at: 0)
            rest = rest.dropLast(3)
        }
        groups.insert(String(rest), at: 0)
        var spellings = [whole + "." + fraction, whole + "," + fraction]
        if groups.count > 1 {
            spellings += [groups.joined(separator: ",") + "." + fraction, groups.joined(separator: ".") + "," + fraction,
                          groups.joined(separator: " ") + "," + fraction]
        }
        return spellings
    }

    /// The results' evidence with the files': mail first, then the files' evidence not
    /// already there, each once. A file's evidence is keyed by its content, so the same file
    /// chosen again, also after a relaunch, counts once. An invoice that mail also brought
    /// is one payment by its reference, as the ledger counts any two messages.
    static func merged(mail: [MailEvidence], files: [MailEvidence]) -> [MailEvidence] {
        let read = Set(mail.map(\.messageID))
        var seen = Set<String>()
        let added = files.filter { !read.contains($0.messageID) && seen.insert($0.id).inserted }
        return mail + added
    }

    /// The results list over mail and files: the mail's own results while the files add
    /// nothing new, otherwise one ledger over both.
    static func result(mail: LedgerResult, mailEvidence: () -> [MailEvidence], files: [MailEvidence],
                       asOf: Date) -> LedgerResult {
        guard !files.isEmpty else { return mail }
        let base = mailEvidence()
        let all = merged(mail: base, files: files)
        guard all.count > base.count else { return mail }
        return SubscriptionLedger.build(from: all, asOf: asOf)
    }

    /// Every message behind a list of results, once: what results kept on disk rebuild from.
    static func evidence(of result: LedgerResult) -> [MailEvidence] {
        var seen = Set<String>()
        return (result.candidates.flatMap(\.evidence) + result.dismissed.flatMap(\.evidence))
            .filter { seen.insert($0.id).inserted }
    }
}
