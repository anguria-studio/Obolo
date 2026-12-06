import Foundation
import PDFKit

/// Parses multi-page digital bank and credit card PDF statements into `StatementCSVParser.ParsedStatement`
/// using PDFKit's visual line geometry (Y-band row reconstruction + token X-coordinate column mapping).
///
/// Built around an OCR-ready `PositionedRow` intermediate representation so a future Vision OCR
/// pass for scanned (`.noText`) PDFs can feed the exact same table parser.
///
/// Fail-closed: if a PDF looks like a bank statement but lacks unambiguous debit/credit polarity
/// (neither separate Debit/Credit columns nor signed amounts), returns `nil` so callers never
/// misclassify incoming transfers as subscription charges.
enum StatementPDFParser {
    /// Maximum pages scanned when a PDF is recognized as a bank statement (a 2-year Revolut or
    /// retail-bank export is routinely 50–120 pages).
    static let maxStatementPages = 200

    /// Horizontal position of a word/token within a reconstructed visual row.
    struct PositionedToken: Sendable, Equatable {
        let text: String
        let minX: Double
        let maxX: Double
        /// UTF-16 range of this token within its parent `PositionedRow.text`.
        let range: NSRange

        var midX: Double { (minX + maxX) / 2.0 }
    }

    /// One visual line on a page, reconstructed by clustering fragments at the same Y-coordinate
    /// and sorting left-to-right by X.
    struct PositionedRow: Sendable, Equatable {
        let page: Int
        let y: Double
        let minX: Double
        let maxX: Double
        let text: String
        let tokens: [PositionedToken]
    }

    // MARK: - Public Entry Points

    /// Parses a raw PDF `Data` blob as a bank/card statement. Returns `nil` if the PDF cannot be
    /// opened, is locked, has no extractable text, or yields no unambiguous transactions.
    static func parse(
        _ data: Data,
        fallbackCurrency: String? = nil,
        maxPages: Int = maxStatementPages
    ) -> StatementCSVParser.ParsedStatement? {
        guard let document = PDFDocument(data: data), !document.isLocked else { return nil }
        return parse(document: document, fallbackCurrency: fallbackCurrency, maxPages: maxPages)
    }

    /// Parses an already-opened `PDFDocument` as a bank/card statement.
    static func parse(
        document: PDFDocument,
        fallbackCurrency: String? = nil,
        maxPages: Int = maxStatementPages
    ) -> StatementCSVParser.ParsedStatement? {
        let pageCount = min(document.pageCount, maxPages)
        var rows: [PositionedRow] = []
        rows.reserveCapacity(pageCount * 35)
        for index in 0..<pageCount {
            if Task.isCancelled { return nil }
            guard let page = document.page(at: index) else { continue }
            rows.append(contentsOf: extractRows(from: page, pageNumber: index + 1))
        }
        guard !rows.isEmpty else { return nil }
        return parse(rows: rows, fallbackCurrency: fallbackCurrency)
    }

    /// Pure row-based entry point (used directly by unit tests and future Vision OCR).
    static func parse(
        rows: [PositionedRow],
        fallbackCurrency: String? = nil
    ) -> StatementCSVParser.ParsedStatement? {
        guard !rows.isEmpty else { return nil }

        let periodContext = detectPeriodAndCurrency(in: rows)
        let isCreditCard = detectCreditCardContext(in: rows)
        let numericDateOrder = inferNumericDateOrder(in: rows, currency: periodContext.currency ?? fallbackCurrency)

        var activeCurrency = periodContext.currency ?? fallbackCurrency?.uppercased()
        var layout: ColumnLayout?
        var candidates: [RawRowCandidate] = []
        candidates.reserveCapacity(min(rows.count, StatementCSVParser.maxTransactions))
        var skippedRows = 0
        var seenHeader = false

        var index = 0
        while index < rows.count {
            if Task.isCancelled { return nil }
            let row = rows[index]
            let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                index += 1
                continue
            }

            // Detect per-section currency switch (e.g. "Personal Account (EUR)" → "Personal Account (USD)").
            if let sectionCurr = detectSectionCurrency(in: trimmed) {
                activeCurrency = sectionCurr
            }

            // Detect table header (merging multi-line wrapped header rows within 16pt vertically).
            if let headerMatch = detectHeader(startingAt: index, in: rows) {
                layout = headerMatch.layout
                seenHeader = true
                index = headerMatch.nextIndex
                continue
            }

            // Skip obvious page headers, footers, and summary totals.
            if isPageBoilerplate(trimmed) {
                index += 1
                continue
            }

            // Try to parse as a dated transaction row.
            if let parsed = parseDatedRow(
                row,
                layout: layout,
                dateOrder: numericDateOrder,
                period: periodContext.period,
                defaultCurrency: activeCurrency
            ) {
                if candidates.count < StatementCSVParser.maxTransactions {
                    candidates.append(parsed)
                } else {
                    skippedRows += 1
                }
                index += 1
                continue
            }

            // Otherwise, check if this is a wrapped continuation of the previous transaction's description.
            if !candidates.isEmpty,
               shouldAttachContinuation(row, after: candidates[candidates.count - 1], layout: layout) {
                let extra = cleanContinuation(trimmed, layout: layout)
                if !extra.isEmpty {
                    let prev = candidates[candidates.count - 1]
                    if prev.description.count < 160 {
                        candidates[candidates.count - 1].description = prev.description + " " + extra
                    }
                    candidates[candidates.count - 1].lastY = row.y
                }
            }
            index += 1
        }

        guard !candidates.isEmpty else { return nil }

        // Fail-closed direction verification:
        // Require either a split Debit/Credit column layout OR explicit sign polarity (at least one
        // negative/debit-marked amount or credit-card statement context). An ambiguous headerless list
        // of unsigned positive numbers must NOT guess debits vs credits.
        let hasSplitColumns = candidates.contains { $0.columnDirection != nil }
        let hasExplicitSign = candidates.contains { $0.explicitSign != nil }
        let hasNegative = candidates.contains { $0.explicitSign == .negative }
        let hasCreditMarker = candidates.contains { $0.explicitSign == .creditMarker }
        guard hasSplitColumns || hasNegative || hasCreditMarker || (isCreditCard && seenHeader && hasExplicitSign == false) else {
            return nil
        }

        // Credit-card polarity detection: when the statement is a credit card statement and >80% of
        // rows are positive while payments/refunds carry `-` or `CR`, positive = debit.
        let positiveCount = candidates.filter { $0.explicitSign == nil || $0.explicitSign == .positive }.count
        let creditCardInverted = !hasSplitColumns && isCreditCard && candidates.count >= 4
            && Double(positiveCount) / Double(candidates.count) >= 0.75

        var transactions: [StatementCSVParser.Transaction] = []
        transactions.reserveCapacity(candidates.count)
        var rowCounter = 1

        for candidate in candidates {
            let desc = cleanDescription(candidate.description, category: candidate.category)
            guard !desc.isEmpty, !isNonTransactionDescription(desc) else {
                skippedRows += 1
                continue
            }
            if let cat = candidate.category?.lowercased(), skippedCategories.contains(cat) {
                skippedRows += 1
                continue
            }
            guard candidate.amount > 0 else {
                skippedRows += 1
                continue
            }

            let direction: StatementCSVParser.Direction
            if let colDir = candidate.columnDirection {
                direction = colDir
            } else if creditCardInverted {
                switch candidate.explicitSign {
                case .negative, .creditMarker:
                    direction = .credit
                case .positive, .debitMarker, nil:
                    direction = .debit
                }
            } else {
                switch candidate.explicitSign {
                case .negative, .debitMarker:
                    direction = .debit
                case .positive, .creditMarker, nil:
                    direction = .credit
                }
            }

            transactions.append(StatementCSVParser.Transaction(
                rowNumber: rowCounter,
                date: candidate.date,
                rawDescription: desc,
                rawDetails: nil,
                amount: candidate.amount,
                currency: candidate.currency ?? activeCurrency,
                direction: direction,
                typeLabel: candidate.category,
                reference: nil,
                pageNumber: candidate.page
            ))
            rowCounter += 1
        }

        guard !transactions.isEmpty else { return nil }
        return StatementCSVParser.ParsedStatement(
            transactions: transactions,
            inferredCurrency: periodContext.currency ?? activeCurrency,
            skippedRows: skippedRows
        )
    }

    // MARK: - PDFKit Row Extraction

    private struct RawFragment {
        let text: String
        let minX: Double
        let maxX: Double
        let y: Double
        let pageRange: NSRange?
    }

    /// Extracts Y-clustered visual rows from one `PDFPage`, capturing token-level X bounds via
    /// `PDFPage.characterBounds(at:)` in O(tokens) time.
    static func extractRows(from page: PDFPage, pageNumber: Int) -> [PositionedRow] {
        let bounds = page.bounds(for: .mediaBox)
        guard let fullSelection = page.selection(for: bounds) else { return [] }
        let lineSelections = fullSelection.selectionsByLine()
        guard !lineSelections.isEmpty else { return [] }

        var fragments: [RawFragment] = []
        fragments.reserveCapacity(lineSelections.count)
        for sel in lineSelections {
            let rawStr = (sel.string ?? "")
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            let leadingSpaces = rawStr.prefix(while: { $0 == " " || $0 == "\t" }).utf16.count
            let raw = rawStr.trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty else { continue }
            let rect = sel.bounds(for: page)
            let rangeCount = sel.numberOfTextRanges(on: page)
            var firstRange: NSRange?
            if rangeCount > 0 {
                let r = sel.range(at: 0, on: page)
                if r.length > leadingSpaces {
                    firstRange = NSRange(location: r.location + leadingSpaces, length: r.length - leadingSpaces)
                }
            }
            fragments.append(RawFragment(
                text: raw,
                minX: Double(rect.minX),
                maxX: Double(rect.maxX),
                y: Double(rect.midY),
                pageRange: firstRange
            ))
        }
        guard !fragments.isEmpty else { return [] }

        // Sort top-to-bottom (higher Y first in PDF coordinates), then left-to-right.
        fragments.sort { lhs, rhs in
            if abs(lhs.y - rhs.y) > 3.5 { return lhs.y > rhs.y }
            return lhs.minX < rhs.minX
        }

        // Cluster fragments sharing the same visual baseline (within 3.5pt).
        var clusters: [[RawFragment]] = []
        for frag in fragments {
            if var last = clusters.last, let anchor = last.first, abs(anchor.y - frag.y) <= 3.5 {
                last.append(frag)
                clusters[clusters.count - 1] = last
            } else {
                clusters.append([frag])
            }
        }

        let pageLength = (page.string as NSString?)?.length ?? 0
        var rows: [PositionedRow] = []
        rows.reserveCapacity(clusters.count)

        for var cluster in clusters {
            cluster.sort { $0.minX < $1.minX }
            var combined = ""
            var tokens: [PositionedToken] = []

            for frag in cluster {
                if !combined.isEmpty { combined.append(" ") }
                let fragOffset = (combined as NSString).length
                combined.append(frag.text)

                // Tokenize whitespace-separated words in this fragment and read exact X bounds
                // from `page.characterBounds(at:)` when the selection has a valid page character range.
                let nsFrag = frag.text as NSString
                var cursor = 0
                while cursor < nsFrag.length {
                    while cursor < nsFrag.length, nsFrag.character(at: cursor) == 32 || nsFrag.character(at: cursor) == 9 {
                        cursor += 1
                    }
                    guard cursor < nsFrag.length else { break }
                    let start = cursor
                    while cursor < nsFrag.length, nsFrag.character(at: cursor) != 32 && nsFrag.character(at: cursor) != 9 {
                        cursor += 1
                    }
                    let localRange = NSRange(location: start, length: cursor - start)
                    let word = nsFrag.substring(with: localRange)
                    let rowRange = NSRange(location: fragOffset + start, length: localRange.length)

                    let (tMinX, tMaxX): (Double, Double)
                    if let pRange = frag.pageRange,
                       pRange.location + start + localRange.length <= pageLength,
                       let selBounds = page.selection(for: NSRange(location: pRange.location + start, length: localRange.length))?.bounds(for: page),
                       selBounds.width > 0 {
                        tMinX = Double(selBounds.minX)
                        tMaxX = Double(selBounds.maxX)
                    } else {
                        tMinX = frag.minX
                        tMaxX = frag.maxX
                    }
                    tokens.append(PositionedToken(text: word, minX: tMinX, maxX: tMaxX, range: rowRange))
                }
            }

            let minX = cluster.map(\.minX).min() ?? 0
            let maxX = cluster.map(\.maxX).max() ?? 0
            let avgY = cluster.map(\.y).reduce(0, +) / Double(cluster.count)
            rows.append(PositionedRow(page: pageNumber, y: avgY, minX: minX, maxX: maxX, text: combined, tokens: tokens))
        }
        return rows
    }

    // MARK: - Header & Column Layout Detection

    private struct ColumnLayout: Equatable {
        var dateMinX: Double
        var descriptionMinX: Double?
        var categoryX: Double?
        /// Single signed amount column ("Money in /out", "Amount", "Importo").
        var amountX: Double?
        /// Separate debit/outflow column ("Money out", "Paid out", "Debit", "Dare", "Uscite").
        var debitX: Double?
        /// Separate credit/inflow column ("Money in", "Paid in", "Credit", "Avere", "Entrate").
        var creditX: Double?
        /// Running balance column ("Balance", "Saldo", "Solde").
        var balanceX: Double?
        /// Rightmost non-transaction columns ("Tax withheld", "Other taxes", "Fees").
        var extraNumericMinX: Double?

        var hasSplitColumns: Bool { debitX != nil && creditX != nil }
    }

    private struct HeaderMatch {
        let layout: ColumnLayout
        let nextIndex: Int
    }

    private static let dateHeaderWords: Set<String> = [
        "date", "data", "datum", "fecha", "dag", "dato",
    ]

    private static let descriptionHeaderWords: Set<String> = [
        "description", "descrizione", "details", "dettagli", "causale", "merchant",
        "payee", "beneficiary", "particulars", "libelle", "libellé", "verwendungszweck",
        "buchungstext", "concepto", "omschrijving", "movimento", "operazione", "transaction",
    ]

    private static let categoryHeaderWords: Set<String> = [
        "category", "categoria", "type", "tipo", "catégorie", "kategorie",
    ]

    private static let balanceHeaderWords: Set<String> = [
        "balance", "saldo", "solde", "kontostand", "running",
    ]

    private static let amountHeaderWords: Set<String> = [
        "amount", "importo", "betrag", "montant", "importe", "bedrag", "value", "valore",
    ]

    private static let debitHeaderWords: Set<String> = [
        "debit", "debits", "dare", "uscite", "addebiti", "addebito", "ausgaben",
        "soll", "débit", "débits", "withdrawal", "withdrawals", "outflow", "spent", "af",
    ]

    private static let creditHeaderWords: Set<String> = [
        "credit", "credits", "avere", "entrate", "accrediti", "accredito", "einnahmen",
        "haben", "crédit", "crédits", "deposit", "deposits", "inflow", "received", "bij",
    ]

    private static let extraHeaderWords: Set<String> = [
        "tax", "taxes", "withheld", "fee", "fees", "commission", "commissioni", "tasse",
    ]

    private static func detectHeader(startingAt startIndex: Int, in rows: [PositionedRow]) -> HeaderMatch? {
        let first = rows[startIndex]
        // A table header never carries a leading transaction date or money value.
        if first.tokens.isEmpty || first.tokens.count > 24 { return nil }
        if extractLeadingDate(in: first.text, dateOrder: .dmy, period: nil) != nil { return nil }
        if !extractMoneyTokens(in: first).isEmpty { return nil }

        let firstWords = first.tokens.map { cleanHeaderToken($0.text) }
        guard let dateIdx = firstWords.firstIndex(where: { dateHeaderWords.contains($0) }) else { return nil }
        let dateToken = first.tokens[dateIdx]

        // Collect wrapped continuation header rows sitting within 16pt below the first header row
        // (e.g. Revolut's "Money in" + "/out", "Tax" + "withheld", "Other" + "taxes").
        var mergedTokens = first.tokens
        var nextIndex = startIndex + 1
        var lowestY = first.y
        while nextIndex < rows.count {
            let next = rows[nextIndex]
            guard next.page == first.page,
                  lowestY - next.y > 0,
                  lowestY - next.y <= 16.0,
                  extractLeadingDate(in: next.text, dateOrder: .dmy, period: nil) == nil,
                  extractMoneyTokens(in: next).isEmpty else { break }
            // Check whether this row looks like header continuation words rather than prose.
            let nextClean = next.tokens.map { cleanHeaderToken($0.text) }
            let looksLikeHeaderWrap = next.tokens.count <= 8 && nextClean.contains { word in
                word.contains("out") || word.contains("in") || word == "withheld" || word == "taxes"
                    || word == "fees" || word == "date" || word == "valuta" || word == "contabile"
                    || word == "operazione" || balanceHeaderWords.contains(word) || debitHeaderWords.contains(word)
                    || creditHeaderWords.contains(word) || amountHeaderWords.contains(word)
            }
            guard looksLikeHeaderWrap else { break }
            mergedTokens.append(contentsOf: next.tokens)
            lowestY = min(lowestY, next.y)
            nextIndex += 1
        }

        // Group header tokens into horizontal column phrases (tokens within 22pt horizontally
        // or stacked vertically at nearly the same X belong to the same column header).
        var layout = ColumnLayout(dateMinX: dateToken.minX)
        var headerSignals = 0

        // First scan multi-word phrases like "money in /out", "money out", "money in", "paid out", "paid in".
        let sortedTokens = mergedTokens.sorted { $0.minX < $1.minX }
        var used = Set<Int>()
        for i in sortedTokens.indices {
            if used.contains(i) { continue }
            let word = cleanHeaderToken(sortedTokens[i].text)
            if word == "money" || word == "paid" {
                var phraseTokens = [i]
                var phrase = word
                for j in (i + 1)..<sortedTokens.count {
                    let gap = sortedTokens[j].minX - sortedTokens[phraseTokens.last!].maxX
                    let alignedX = abs(sortedTokens[j].minX - sortedTokens[i].minX) <= 35
                    guard gap <= 18 || alignedX else { continue }
                    let nextW = cleanHeaderToken(sortedTokens[j].text)
                    if nextW == "in" || nextW == "out" || nextW == "/out" || nextW == "in/out" || nextW == "out/in" {
                        phrase += " " + nextW
                        phraseTokens.append(j)
                    }
                }
                let midX = (sortedTokens[phraseTokens.first!].minX + sortedTokens[phraseTokens.last!].maxX) / 2.0
                if phrase.contains("in") && phrase.contains("out") {
                    layout.amountX = midX
                    headerSignals += 1
                    used.formUnion(phraseTokens)
                } else if phrase.contains("out") {
                    layout.debitX = midX
                    headerSignals += 1
                    used.formUnion(phraseTokens)
                } else if phrase.contains("in") {
                    layout.creditX = midX
                    headerSignals += 1
                    used.formUnion(phraseTokens)
                }
            }
        }

        for (i, tok) in sortedTokens.enumerated() where !used.contains(i) {
            let w = cleanHeaderToken(tok.text)
            guard !w.isEmpty else { continue }
            if descriptionHeaderWords.contains(w) {
                if layout.descriptionMinX == nil { layout.descriptionMinX = tok.minX }
                headerSignals += 1
            } else if categoryHeaderWords.contains(w) {
                if layout.categoryX == nil { layout.categoryX = tok.minX }
                headerSignals += 1
            } else if balanceHeaderWords.contains(w) {
                if layout.balanceX == nil { layout.balanceX = tok.midX }
                headerSignals += 1
            } else if debitHeaderWords.contains(w) {
                if layout.debitX == nil { layout.debitX = tok.midX }
                headerSignals += 1
            } else if creditHeaderWords.contains(w) {
                if layout.creditX == nil { layout.creditX = tok.midX }
                headerSignals += 1
            } else if amountHeaderWords.contains(w) {
                if layout.amountX == nil { layout.amountX = tok.midX }
                headerSignals += 1
            } else if extraHeaderWords.contains(w) {
                layout.extraNumericMinX = min(layout.extraNumericMinX ?? tok.minX, tok.minX)
            }
        }

        // Require Date + at least one amount/balance/description column to confirm it's a table header.
        guard headerSignals >= 2 || (headerSignals >= 1 && (layout.amountX != nil || layout.debitX != nil || layout.creditX != nil)) else {
            return nil
        }
        return HeaderMatch(layout: layout, nextIndex: nextIndex)
    }

    private static func cleanHeaderToken(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: CharacterSet(charactersIn: " :.,()[]"))
    }

    // MARK: - Row Parsing

    private enum SignMarker: Equatable {
        case negative
        case positive
        case debitMarker
        case creditMarker
    }

    private struct RawRowCandidate {
        let page: Int
        var lastY: Double
        let date: Date
        var description: String
        let category: String?
        let amount: Decimal
        let currency: String?
        let columnDirection: StatementCSVParser.Direction?
        let explicitSign: SignMarker?
    }

    private struct MoneyHit {
        let range: NSRange
        let midX: Double
        let minX: Double
        let amount: Decimal
        let currency: String?
        let sign: SignMarker?
        let hasCurrencyOrSign: Bool
    }

    private static func parseDatedRow(
        _ row: PositionedRow,
        layout: ColumnLayout?,
        dateOrder: DateOrder,
        period: (start: Date, end: Date)?,
        defaultCurrency: String?
    ) -> RawRowCandidate? {
        guard let firstDate = extractLeadingDate(in: row.text, dateOrder: dateOrder, period: period) else {
            return nil
        }
        // If we know the Date column X, reject lines whose text starts far to the right (e.g. page header dates).
        if let layout, row.minX > layout.dateMinX + 80 {
            return nil
        }

        let ns = row.text as NSString
        var descStart = firstDate.endOffset
        // Consume an optional second adjacent date (Booking Date + Value Date in European statements).
        let afterFirst = ns.substring(from: descStart)
        let leadingSpaces = afterFirst.prefix(while: { $0 == " " || $0 == "\t" }).count
        let trimmedAfter = String(afterFirst.dropFirst(leadingSpaces))
        if let secondDate = extractLeadingDate(in: trimmedAfter, dateOrder: dateOrder, period: period) {
            descStart += leadingSpaces + secondDate.endOffset
        }

        let moneyHits = extractMoneyTokens(in: row, startingAt: descStart)
        guard !moneyHits.isEmpty else { return nil }

        // Choose which money hit is the transaction amount (and whether column position determines direction).
        let selected: (hit: MoneyHit, columnDirection: StatementCSVParser.Direction?)
        if let layout, layout.hasSplitColumns, let debitX = layout.debitX, let creditX = layout.creditX {
            guard let picked = pickFromSplitColumns(moneyHits, debitX: debitX, creditX: creditX,
                                                    balanceX: layout.balanceX, extraMinX: layout.extraNumericMinX) else {
                return nil
            }
            selected = picked
        } else if let layout, let amountX = layout.amountX {
            guard let picked = pickFromSingleColumn(moneyHits, amountX: amountX,
                                                    balanceX: layout.balanceX, extraMinX: layout.extraNumericMinX) else {
                return nil
            }
            selected = (picked, nil)
        } else {
            // No header column anchor: require at least one money hit with currency or sign, and
            // take the FIRST money hit (trailing numbers on bank rows are running balance / fees).
            guard let firstHit = moneyHits.first(where: { $0.hasCurrencyOrSign }) ?? (layout != nil ? moneyHits.first : nil) else {
                return nil
            }
            selected = (firstHit, nil)
        }

        // Slice description text between the date(s) and the first money hit (or category column).
        let firstMoneyStart = moneyHits.map(\.range.location).min() ?? selected.hit.range.location
        guard firstMoneyStart >= descStart else { return nil }
        let rawMid = ns.substring(with: NSRange(location: descStart, length: firstMoneyStart - descStart))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawMid.isEmpty else { return nil }

        let (description, category) = splitTrailingCategory(rawMid, row: row, descStart: descStart,
                                                            moneyStart: firstMoneyStart, layout: layout)
        guard !description.isEmpty else { return nil }

        return RawRowCandidate(
            page: row.page,
            lastY: row.y,
            date: firstDate.date,
            description: description,
            category: category,
            amount: selected.hit.amount,
            currency: selected.hit.currency ?? defaultCurrency,
            columnDirection: selected.columnDirection,
            explicitSign: selected.hit.sign
        )
    }

    private static func pickFromSplitColumns(
        _ hits: [MoneyHit],
        debitX: Double,
        creditX: Double,
        balanceX: Double?,
        extraMinX: Double?
    ) -> (hit: MoneyHit, columnDirection: StatementCSVParser.Direction?)? {
        var best: (hit: MoneyHit, dir: StatementCSVParser.Direction, dist: Double)?
        for hit in hits {
            if let extraMinX, hit.midX >= extraMinX - 10 { continue }
            let dDebit = abs(hit.midX - debitX)
            let dCredit = abs(hit.midX - creditX)
            let dBalance = balanceX.map { abs(hit.midX - $0) } ?? Double.greatestFiniteMagnitude
            let minDC = min(dDebit, dCredit)
            // Skip if clearly closer to Balance than to either Debit or Credit.
            if dBalance < minDC { continue }
            let dir: StatementCSVParser.Direction = dDebit <= dCredit ? .debit : .credit
            if best == nil || minDC < best!.dist {
                best = (hit, dir, minDC)
            }
        }
        guard let best else { return nil }
        return (best.hit, best.dir)
    }

    private static func pickFromSingleColumn(
        _ hits: [MoneyHit],
        amountX: Double,
        balanceX: Double?,
        extraMinX: Double?
    ) -> MoneyHit? {
        // When token X-coordinates are accurate, pick the money hit closest to `amountX`
        // (excluding Balance and trailing Tax/Fee columns).
        let eligible = hits.filter { hit in
            if let extraMinX, hit.midX >= extraMinX - 10 { return false }
            if let balanceX {
                let dAmt = abs(hit.midX - amountX)
                let dBal = abs(hit.midX - balanceX)
                if dBal + 6 < dAmt { return false }
            }
            return true
        }
        if let closest = eligible.min(by: { abs($0.midX - amountX) < abs($1.midX - amountX) }) {
            return closest
        }
        // Fallback when synthetic rows have uniform X: the first money hit is always the transaction amount
        // when Balance sits to its right.
        return hits.first
    }

    // MARK: - Continuation Line Handling

    private static func shouldAttachContinuation(
        _ row: PositionedRow,
        after previous: RawRowCandidate,
        layout: ColumnLayout?
    ) -> Bool {
        guard row.page == previous.page else { return false }
        let verticalGap = previous.lastY - row.y
        guard verticalGap > 2, verticalGap <= 20 else { return false }
        guard extractMoneyTokens(in: row).isEmpty else { return false }
        let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 90 else { return false }
        if let descX = layout?.descriptionMinX {
            // Continuation must align near the description column (not a full-width footer or right column).
            guard row.minX >= descX - 30, row.minX <= descX + 80 else { return false }
        }
        return true
    }

    private static func cleanContinuation(_ text: String, layout: ColumnLayout?) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"(?i)^(?:card ending|card\s*\*{2,4}|value date|data valuta|reference|rif\.|page \d+)"#, options: .regularExpression) != nil {
            return ""
        }
        return trimmed
    }

    // MARK: - Category Stripping & Filtering

    private static let trailingCategoryValues: [String] = [
        "card payment", "direct debit", "bank transfer", "standing order", "cash withdrawal",
        "top up", "top-up", "topup", "merchant", "others", "other", "refund", "atm", "exchange", "transfers",
        "transfer", "card", "cash", "interest", "reward", "rewards", "pocket", "vault",
        "savings", "subscriptions", "subscription", "shopping", "groceries", "restaurants",
        "transport", "travel", "utilities", "entertainment", "general", "services", "health",
        "fees", "fee", "income", "salary",
    ]

    private static let skippedCategories: Set<String> = [
        "top up", "top-up", "topup", "atm", "exchange", "interest", "reward", "rewards", "savings", "vault", "pocket", "salary",
    ]

    private static func splitTrailingCategory(
        _ rawMid: String,
        row: PositionedRow,
        descStart: Int,
        moneyStart: Int,
        layout: ColumnLayout?
    ) -> (description: String, category: String?) {
        // 1. If we have a Category column X-coordinate, extract tokens sitting in that column.
        if let catX = layout?.categoryX {
            let midTokens = row.tokens.filter { $0.range.location >= descStart && $0.range.location < moneyStart }
            let descTokens = midTokens.filter { $0.minX < catX - 10 }
            let catTokens = midTokens.filter { $0.minX >= catX - 10 }
            if !descTokens.isEmpty && !catTokens.isEmpty {
                let desc = descTokens.map(\.text).joined(separator: " ")
                let cat = catTokens.map(\.text).joined(separator: " ")
                return (desc, cat)
            }
        }

        // 2. Fallback: strip a known trailing category label when a Category header was seen
        // (e.g. "LastPass Merchant" → ("LastPass", "Merchant"), "Google One Refund" → ("Google One", "Refund")).
        if layout?.categoryX != nil {
            let lower = rawMid.lowercased()
            for cat in trailingCategoryValues {
                let suffix = " " + cat
                if lower.hasSuffix(suffix), rawMid.count > suffix.count + 1 {
                    let desc = String(rawMid.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                    let matchedCat = String(rawMid.suffix(cat.count))
                    return (desc, matchedCat)
                }
            }
        }
        return (rawMid, nil)
    }

    private static func cleanDescription(_ raw: String, category: String?) -> String {
        var text = raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("Card payment ") || text.hasPrefix("Direct debit ") {
            text = text.replacingOccurrences(of: #"^(?:Card payment|Direct debit)\s+"#, with: "", options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isNonTransactionDescription(_ text: String) -> Bool {
        let lower = text.lowercased()
        let blocked = [
            "opening balance", "closing balance", "balance brought forward", "balance carried forward",
            "starting balance", "ending balance", "saldo iniziale", "saldo finale", "saldo precedente",
            "saldo contabile", "totale movimenti", "total", "subtotal", "cash withdrawal",
        ]
        return blocked.contains { lower == $0 || lower.hasPrefix($0 + " ") }
    }

    private static func isPageBoilerplate(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.hasPrefix("custom statement") || lower.hasPrefix("generated on ") || lower.hasPrefix("page ") {
            return true
        }
        if lower.hasPrefix("opening balance") || lower.hasPrefix("closing balance")
            || lower.hasPrefix("saldo iniziale") || lower.hasPrefix("saldo finale")
            || lower.hasPrefix("date of birth") || lower.hasPrefix("tax residency")
            || lower.hasPrefix("account number") || lower.hasPrefix("financial institution") {
            return true
        }
        return false
    }

    // MARK: - Section Currency & Period Context

    private struct PeriodCurrencyContext {
        let currency: String?
        let period: (start: Date, end: Date)?
    }

    private static func detectSectionCurrency(in text: String) -> String? {
        // e.g. "Personal Account (EUR)", "Account (USD)", "Currency: GBP", "Valuta: EUR".
        if let m = firstMatch(#"\((EUR|USD|GBP|CHF|CAD|AUD|JPY|SEK|NOK|DKK|PLN|CZK|HUF|RON|SGD|HKD|NZD)\)"#, in: text) {
            return m[1].uppercased()
        }
        if let m = firstMatch(#"(?i)\b(?:currency|valuta|divisa|devise|w[äa]hrung)\s*[:–-]?\s*(EUR|USD|GBP|CHF|CAD|AUD|JPY|SEK|NOK|DKK|PLN)\b"#, in: text) {
            return m[1].uppercased()
        }
        return nil
    }

    private static func detectPeriodAndCurrency(in rows: [PositionedRow]) -> PeriodCurrencyContext {
        var currency: String?
        var period: (start: Date, end: Date)?

        for row in rows.prefix(80) {
            if currency == nil, let found = detectSectionCurrency(in: row.text) {
                currency = found
            }
            if period == nil, let range = extractPeriodRange(in: row.text) {
                period = range
            }
            if currency != nil && period != nil { break }
        }
        if currency == nil {
            // Fall back to the most frequent currency symbol seen on the first few pages.
            var counts: [String: Int] = [:]
            for row in rows.prefix(120) {
                for hit in extractMoneyTokens(in: row) {
                    if let c = hit.currency { counts[c, default: 0] += 1 }
                }
            }
            currency = counts.max { $0.value < $1.value }?.key
        }
        return PeriodCurrencyContext(currency: currency, period: period)
    }

    private static func detectCreditCardContext(in rows: [PositionedRow]) -> Bool {
        for row in rows.prefix(40) {
            if row.text.range(of: #"(?i)\b(?:credit card|carta di credito|carte de cr[ée]dit|kreditkarte|american express|visa statement|mastercard statement|apple card)\b"#, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private static func extractPeriodRange(in text: String) -> (start: Date, end: Date)? {
        // "Dec 31, 2024 - Dec 6, 2026" or "01/01/2026 - 31/12/2026"
        let separators = [" - ", " – ", " — ", " to ", " al ", " au ", " bis "]
        for sep in separators {
            guard let range = text.range(of: sep, options: .caseInsensitive) else { continue }
            let left = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if let start = extractLeadingDate(in: left, dateOrder: .dmy, period: nil)?.date,
               let end = extractLeadingDate(in: right, dateOrder: .dmy, period: nil)?.date,
               end >= start {
                return (start, end)
            }
        }
        return nil
    }

    // MARK: - Money Extraction

    private static let moneyRegex: NSRegularExpression = {
        // Matches:
        // 1. Optional sign + currency symbol/code + number: "-€17.00", "€-17.00", "US$20.00", "+£12.50", "EUR 19,99"
        // 2. Optional sign + number + currency symbol/code: "-17,00 €", "1.234,56 EUR", "(19.99)"
        // 3. Optional sign + bare decimal with 2 fraction digits + optional CR/DR: "-17,00", "1.234,56", "19.99 CR"
        let curr = #"(?:US\$|CA\$|A\$|EUR|USD|GBP|CHF|CAD|AUD|JPY|SEK|NOK|DKK|PLN|CZK|HUF|RON|SGD|HKD|NZD|[€$£¥])"#
        let num = #"(?:\d{1,3}(?:[.,']\d{3})+[.,]\d{2}|\d+[.,]\d{2})"#
        let p1 = #"(?<![A-Za-z0-9])([-+−]?)\s*(\#(curr))\s*([-+−]?)\s*(\#(num))(?:\s*(CR|DR))?(?![A-Za-z0-9.,])"#
        let p2 = #"(?<![A-Za-z0-9])([-+−]?)\s*(\#(num))\s*(\#(curr))(?:\s*(CR|DR))?(?![A-Za-z0-9.,])"#
        let p3 = #"(?<![A-Za-z0-9/.-])(\()?([-+−]?)(\#(num))(\))?(?:\s*(CR|DR))?(?![A-Za-z0-9/.,-])"#
        return try! NSRegularExpression(pattern: "\(p1)|\(p2)|\(p3)")
    }()

    private static func extractMoneyTokens(in row: PositionedRow, startingAt offset: Int = 0) -> [MoneyHit] {
        let ns = row.text as NSString
        guard offset < ns.length else { return [] }
        let searchRange = NSRange(location: offset, length: ns.length - offset)
        let matches = moneyRegex.matches(in: row.text, range: searchRange)
        guard !matches.isEmpty else { return [] }

        var hits: [MoneyHit] = []
        hits.reserveCapacity(matches.count)

        for m in matches {
            let fullRange = m.range
            let rawNum: String
            let rawCurr: String?
            let signStr: String
            let crdr: String
            let hasCurrencyOrSign: Bool
            var parenthesized = false

            if m.range(at: 4).location != NSNotFound {
                // Pattern 1: sign + curr + sign + num + crdr
                let s1 = ns.substring(with: m.range(at: 1))
                let s2 = ns.substring(with: m.range(at: 3))
                signStr = !s1.isEmpty ? s1 : s2
                rawCurr = ns.substring(with: m.range(at: 2))
                rawNum = ns.substring(with: m.range(at: 4))
                crdr = m.range(at: 5).location != NSNotFound ? ns.substring(with: m.range(at: 5)) : ""
                hasCurrencyOrSign = true
            } else if m.range(at: 7).location != NSNotFound {
                // Pattern 2: sign + num + curr + crdr
                signStr = ns.substring(with: m.range(at: 6))
                rawNum = ns.substring(with: m.range(at: 7))
                rawCurr = ns.substring(with: m.range(at: 8))
                crdr = m.range(at: 9).location != NSNotFound ? ns.substring(with: m.range(at: 9)) : ""
                hasCurrencyOrSign = true
            } else if m.range(at: 12).location != NSNotFound {
                // Pattern 3: bare decimal with optional parens / sign / CR / DR
                let openParen = m.range(at: 10).location != NSNotFound
                let closeParen = m.range(at: 13).location != NSNotFound
                parenthesized = openParen && closeParen
                signStr = ns.substring(with: m.range(at: 11))
                rawNum = ns.substring(with: m.range(at: 12))
                rawCurr = nil
                crdr = m.range(at: 14).location != NSNotFound ? ns.substring(with: m.range(at: 14)) : ""
                hasCurrencyOrSign = !signStr.isEmpty || parenthesized || !crdr.isEmpty
            } else {
                continue
            }

            guard let parsed = StatementCSVParser.parseMoney(rawNum) else { continue }
            let amount = abs(parsed.value)
            let currency = rawCurr.flatMap(mapCurrency)

            let sign: SignMarker?
            if crdr.caseInsensitiveCompare("CR") == .orderedSame {
                sign = .creditMarker
            } else if crdr.caseInsensitiveCompare("DR") == .orderedSame {
                sign = .debitMarker
            } else if signStr == "-" || signStr == "−" || parenthesized {
                sign = .negative
            } else if signStr == "+" {
                sign = .positive
            } else {
                sign = nil
            }

            let (minX, midX) = xPosition(for: fullRange, in: row)
            hits.append(MoneyHit(
                range: fullRange,
                midX: midX,
                minX: minX,
                amount: amount,
                currency: currency,
                sign: sign,
                hasCurrencyOrSign: hasCurrencyOrSign
            ))
        }
        return hits
    }

    private static func xPosition(for range: NSRange, in row: PositionedRow) -> (minX: Double, midX: Double) {
        let overlapping = row.tokens.filter { tok in
            NSIntersectionRange(tok.range, range).length > 0
        }
        if let first = overlapping.first, let last = overlapping.last {
            return (first.minX, (first.minX + last.maxX) / 2.0)
        }
        return (row.minX, (row.minX + row.maxX) / 2.0)
    }

    private static func mapCurrency(_ raw: String) -> String? {
        switch raw.uppercased() {
        case "€", "EUR": "EUR"
        case "$", "US$", "USD": "USD"
        case "£", "GBP": "GBP"
        case "¥", "JPY": "JPY"
        case "CA$", "CAD": "CAD"
        case "A$", "AUD": "AUD"
        case "CHF", "SEK", "NOK", "DKK", "PLN", "CZK", "HUF", "RON", "SGD", "HKD", "NZD": raw.uppercased()
        default: nil
        }
    }

    // MARK: - Date Extraction & Disambiguation

    private enum DateOrder { case dmy, mdy }

    private static let gmtCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }()

    private static let monthMap: [String: Int] = [
        "jan": 1, "january": 1, "gen": 1, "gennaio": 1, "janv": 1, "janvier": 1, "januar": 1, "ene": 1, "enero": 1,
        "feb": 2, "february": 2, "febbraio": 2, "fev": 2, "fevrier": 2, "februar": 2, "febrero": 2,
        "mar": 3, "march": 3, "marzo": 3, "mars": 3, "marz": 3, "mrt": 3,
        "apr": 4, "april": 4, "aprile": 4, "avr": 4, "avril": 4, "abr": 4, "abril": 4,
        "may": 5, "mag": 5, "maggio": 5, "mai": 5, "mayo": 5, "mei": 5,
        "jun": 6, "june": 6, "giu": 6, "giugno": 6, "juin": 6, "juni": 6, "junio": 6,
        "jul": 7, "july": 7, "lug": 7, "luglio": 7, "juil": 7, "juillet": 7, "juli": 7, "julio": 7,
        "aug": 8, "august": 8, "ago": 8, "agosto": 8, "aout": 8,
        "sep": 9, "sept": 9, "september": 9, "set": 9, "settembre": 9, "septembre": 9, "septiembre": 9,
        "oct": 10, "october": 10, "ott": 10, "ottobre": 10, "octobre": 10, "okt": 10, "oktober": 10, "octubre": 10, "out": 10,
        "nov": 11, "november": 11, "novembre": 11, "noviembre": 11,
        "dec": 12, "december": 12, "dic": 12, "dicembre": 12, "decembre": 12, "dez": 12, "dezember": 12, "diciembre": 12,
    ]

    private static func inferNumericDateOrder(in rows: [PositionedRow], currency: String?) -> DateOrder {
        var dmyProof = 0
        var mdyProof = 0
        for row in rows {
            if let m = firstMatch(#"^(\d{1,2})[./-](\d{1,2})(?:[./-](\d{2,4}))?\b"#, in: row.text),
               let a = Int(m[1]), let b = Int(m[2]) {
                if a > 12 && b <= 12 { dmyProof += 1 }
                if b > 12 && a <= 12 { mdyProof += 1 }
            }
        }
        if dmyProof > mdyProof { return .dmy }
        if mdyProof > dmyProof { return .mdy }
        return currency == "USD" ? .mdy : .dmy
    }

    private static func extractLeadingDate(
        in text: String,
        dateOrder: DateOrder,
        period: (start: Date, end: Date)?
    ) -> (date: Date, endOffset: Int)? {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))

        // 1. ISO: "2026-08-03"
        if let m = firstMatch(#"^(\d{4})-(\d{2})-(\d{2})(?:\s+\d{2}:\d{2}(?::\d{2})?)?\b"#, in: text),
           let y = Int(m[1]), let mo = Int(m[2]), let d = Int(m[3]),
           let date = makeDate(year: y, month: mo, day: d) {
            return (date, (m[0] as NSString).length)
        }

        // 2. Month-first text: "Dec 31, 2024" or "Dec 31 2024" or "Dec 31"
        if let m = firstMatch(#"^([a-z]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?\b"#, in: folded),
           let mo = monthMap[m[1]], let d = Int(m[2]) {
            let y = Int(m[3]) ?? inferYear(month: mo, day: d, period: period)
            if let y, let date = makeDate(year: y, month: mo, day: d) {
                return (date, (m[0] as NSString).length)
            }
        }

        // 3. Day-first text: "31 Dec 2024" or "31. Dez. 2024" or "31 dic"
        if let m = firstMatch(#"^(\d{1,2})(?:st|nd|rd|th)?\.?\s+([a-z]{3,9})\.?(?:\s+(\d{2,4}))?\b"#, in: folded),
           let d = Int(m[1]), let mo = monthMap[m[2]] {
            let y: Int?
            if !m[3].isEmpty, let rawY = Int(m[3]) {
                y = rawY < 100 ? 2000 + rawY : rawY
            } else {
                y = inferYear(month: mo, day: d, period: period)
            }
            if let y, let date = makeDate(year: y, month: mo, day: d) {
                return (date, (m[0] as NSString).length)
            }
        }

        // 4. Numeric: "03/08/2026", "03.08.26", "03/08" (slashes only when yearless so decimals never match).
        if let m = firstMatch(#"^(\d{1,2})([./-])(\d{1,2})(?:\2(\d{2,4}))?\b"#, in: text),
           let a = Int(m[1]), let b = Int(m[3]) {
            let sep = m[2]
            let rawYear = m[4]
            if rawYear.isEmpty && sep != "/" { return nil }
            let (d, mo): (Int, Int) = dateOrder == .mdy ? (b, a) : (a, b)
            let y: Int?
            if !rawYear.isEmpty, let parsedY = Int(rawYear) {
                y = parsedY < 100 ? 2000 + parsedY : parsedY
            } else {
                y = inferYear(month: mo, day: d, period: period)
            }
            if let y, let date = makeDate(year: y, month: mo, day: d) {
                return (date, (m[0] as NSString).length)
            }
        }

        return nil
    }

    private static func inferYear(month: Int, day: Int, period: (start: Date, end: Date)?) -> Int? {
        guard let period else { return nil }
        let startYear = gmtCalendar.component(.year, from: period.start)
        let endYear = gmtCalendar.component(.year, from: period.end)
        if startYear == endYear { return endYear }
        for year in stride(from: endYear, through: startYear, by: -1) {
            if let candidate = makeDate(year: year, month: month, day: day),
               candidate >= period.start && candidate <= period.end {
                return year
            }
        }
        return endYear
    }

    private static func makeDate(year: Int, month: Int, day: Int) -> Date? {
        guard (2000...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        guard let d = DateComponents(calendar: gmtCalendar, timeZone: .gmt, year: year, month: month, day: day).date else { return nil }
        let check = gmtCalendar.dateComponents([.year, .month, .day], from: d)
        guard check.year == year && check.month == month && check.day == day else { return nil }
        return d
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<match.numberOfRanges).map { idx in
            let range = match.range(at: idx)
            return range.location == NSNotFound ? "" : ns.substring(with: range)
        }
    }
}
