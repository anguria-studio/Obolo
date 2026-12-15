import Foundation
import OboloCore

/// Parses bank and credit card CSV statements into dated transactions without requiring
/// bank-specific templates. Handles UTF-8 / UTF-16 / Windows-1252 encodings, comma / semicolon /
/// tab delimiters, bank preamble metadata rows, multilingual column headers, split debit/credit
/// or signed amount columns, column-wide DMY vs MDY date disambiguation, and European or US
/// number formatting.
enum StatementCSVParser {
    enum Direction: Sendable, Equatable {
        /// Money left the account (a card purchase, direct debit, or charge).
        case debit
        /// Money entered the account (a refund, reversal, or deposit).
        case credit
    }

    struct Transaction: Sendable, Equatable {
        /// 1-based line number in the CSV file.
        let rowNumber: Int
        /// Calendar day in GMT (matching `SubscriptionLedger.calendar`).
        let date: Date
        /// Primary merchant / counterparty / description text from the statement.
        let rawDescription: String
        /// Optional secondary detail / memo / causale column when distinct from `rawDescription`.
        let rawDetails: String?
        /// Positive transaction amount.
        let amount: Decimal
        /// ISO 4217 uppercase currency code, when stated or inferred from the file.
        let currency: String?
        let direction: Direction
        /// Optional transaction type column value (e.g. "CARD_PAYMENT", "DIRECT_DEBIT").
        let typeLabel: String?
        /// Optional bank/card transaction reference or ID.
        let reference: String?
        /// 1-based page number when extracted from a multi-page PDF statement.
        var pageNumber: Int? = nil
    }

    struct ParsedStatement: Sendable, Equatable {
        let transactions: [Transaction]
        /// Currency inferred from file preamble or amount column header, if any.
        let inferredCurrency: String?
        /// Rows skipped because they were pending/reverted/cancelled, internal transfers, or blank.
        let skippedRows: Int
    }

    /// Cap parsed transactions so huge multi-year statements remain fast and bounded.
    static let maxTransactions = 50_000

    static let gmtCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }()

    // MARK: - Detection & Decoding

    /// Quick sniff to distinguish CSV/TSV text files from PDFs or arbitrary binary files.
    static func looksLikeCSV(_ data: Data, name: String) -> Bool {
        guard !data.isEmpty, !MailReader.looksLikePDF(data) else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        // Never treat a `.pdf` file with corrupt/missing magic bytes as CSV.
        if ext == "pdf" { return false }
        // Reject ZIP archives (xlsx/docx/pages) and common binary magic headers.
        if data.count >= 4 {
            let magic = [UInt8](data.prefix(4))
            if magic == [0x50, 0x4B, 0x03, 0x04] || magic == [0x89, 0x50, 0x4E, 0x47] || magic == [0xFF, 0xD8, 0xFF, 0xE0] {
                return false
            }
        }
        guard let text = decodeText(data) else { return false }
        let nonEmpty = text.split(whereSeparator: \.isNewline).prefix(30).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard nonEmpty.count >= 2 else { return false }
        if ext == "csv" || ext == "tsv" { return true }
        // For extensionless or `.txt` files, require a recognizable delimited statement header.
        return detectLayout(in: text) != nil
    }

    /// A transaction table `parse` would read: date, description and amount headers in one of
    /// the first rows, with any of the delimiters. A dropped CSV with one is a statement,
    /// whatever else its header says (`ImportDrop.csvKind`).
    static func recognizesLayout(_ text: String) -> Bool {
        detectLayout(in: text) != nil
    }

    /// Decodes UTF-8 (with or without BOM), UTF-16 (with BOM), or Windows-1252 / Latin-1.
    static func decodeText(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if data.count >= 2 {
            let b0 = data[data.startIndex], b1 = data[data.index(after: data.startIndex)]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
                return String(data: data, encoding: .utf16)
            }
        }
        // Reject arbitrary binary files containing NUL bytes.
        if data.prefix(8192).contains(0) { return nil }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.hasPrefix("\u{FEFF}") ? String(utf8.dropFirst()) : utf8
        }
        if let win = String(data: data, encoding: .windowsCP1252) { return win }
        return String(data: data, encoding: .isoLatin1)
    }

    // MARK: - Main Entry

    /// Parses a bank or card CSV statement. Returns `nil` when the file is not a recognizable
    /// transaction table (e.g. missing date, description, or amount columns, or an Obolo
    /// subscription-list export).
    static func parse(_ data: Data, fallbackCurrency: String? = nil) -> ParsedStatement? {
        guard let text = decodeText(data) else { return nil }
        return parse(text, fallbackCurrency: fallbackCurrency)
    }

    static func parse(_ text: String, fallbackCurrency: String? = nil) -> ParsedStatement? {
        guard let layout = detectLayout(in: text) else { return nil }
        let columns = layout.columns
        let dataRows = Array(layout.rows.dropFirst(layout.headerIndex + 1).prefix(maxTransactions))
        guard !dataRows.isEmpty else {
            return ParsedStatement(transactions: [], inferredCurrency: layout.inferredCurrency ?? fallbackCurrency, skippedRows: 0)
        }

        let effectiveCurrency = layout.inferredCurrency ?? fallbackCurrency
        let rowCurrencyHint: String? = {
            for entry in dataRows.prefix(20) {
                let colDetail = columns.currency.flatMap {
                    entry.fields.indices.contains($0) ? normalizeCurrencyDetail(entry.fields[$0]) : nil
                }
                let cellDetail = (columns.amount ?? columns.debit).flatMap {
                    entry.fields.indices.contains($0) ? extractCurrencyDetail(entry.fields[$0], allowLowercaseCode: true) : nil
                }
                if let resolved = resolveCurrency([colDetail, cellDetail, layout.headerCurrency, layout.preambleCurrency]) {
                    return resolved
                }
            }
            return layout.inferredCurrency
        }()
        let dateOrder = inferDateOrder(
            rows: dataRows,
            dateColumn: columns.date,
            delimiter: layout.delimiter,
            currencyHint: rowCurrencyHint ?? fallbackCurrency
        )

        struct RawRow {
            let rowNumber: Int
            let date: Date
            let description: String
            let details: String?
            let signedAmount: Decimal?
            let debit: Decimal?
            let credit: Decimal?
            let directionHint: Direction?
            let currency: String?
            let typeLabel: String?
            let reference: String?
        }

        var rawRows: [RawRow] = []
        rawRows.reserveCapacity(min(dataRows.count, 1024))
        var skipped = 0

        for entry in dataRows {
            let fields = entry.fields
            func cell(_ index: Int?) -> String {
                guard let index, fields.indices.contains(index) else { return "" }
                return fields[index].trimmingCharacters(in: .whitespacesAndNewlines)
            }

            if let statusIdx = columns.status {
                let status = normalizedHeader(cell(statusIdx))
                if !status.isEmpty && isSkippedStatus(status) {
                    skipped += 1
                    continue
                }
            }

            let dateText = cell(columns.date)
            guard let date = parseDate(dateText, order: dateOrder) else {
                skipped += 1
                continue
            }

            let primaryDesc = cell(columns.description)
            let secondaryDesc = cell(columns.details)
            let description: String
            let details: String?
            if primaryDesc.isEmpty && !secondaryDesc.isEmpty {
                description = secondaryDesc
                details = nil
            } else {
                description = primaryDesc
                details = (!secondaryDesc.isEmpty && secondaryDesc.caseInsensitiveCompare(primaryDesc) != .orderedSame) ? secondaryDesc : nil
            }
            guard !description.isEmpty else {
                skipped += 1
                continue
            }

            let typeText = cell(columns.type)
            if isInternalOrNoiseMovement(description: description, details: details, typeLabel: typeText) {
                skipped += 1
                continue
            }

            let colCurrency = normalizeCurrencyDetail(cell(columns.currency))
            var cellCurrency: ExtractedCurrency?
            var signedAmount: Decimal?
            var debitAmount: Decimal?
            var creditAmount: Decimal?

            if let debitIdx = columns.debit, let creditIdx = columns.credit {
                if let parsed = parseMoneyDetailed(cell(debitIdx), delimiter: layout.delimiter), parsed.value != 0 {
                    debitAmount = abs(parsed.value)
                    cellCurrency = cellCurrency ?? parsed.currency
                }
                if let parsed = parseMoneyDetailed(cell(creditIdx), delimiter: layout.delimiter), parsed.value != 0 {
                    creditAmount = abs(parsed.value)
                    cellCurrency = cellCurrency ?? parsed.currency
                }
                if debitAmount == nil && creditAmount == nil {
                    skipped += 1
                    continue
                }
            } else if let amountIdx = columns.amount {
                guard let parsed = parseMoneyDetailed(cell(amountIdx), delimiter: layout.delimiter), parsed.value != 0 else {
                    skipped += 1
                    continue
                }
                signedAmount = parsed.value
                cellCurrency = parsed.currency
            } else if let debitIdx = columns.debit {
                guard let parsed = parseMoneyDetailed(cell(debitIdx), delimiter: layout.delimiter), parsed.value != 0 else {
                    skipped += 1
                    continue
                }
                debitAmount = abs(parsed.value)
                cellCurrency = parsed.currency
            } else {
                skipped += 1
                continue
            }

            let rowCurrency = resolveCurrency(
                [colCurrency, cellCurrency, layout.headerCurrency, layout.preambleCurrency],
                fallback: fallbackCurrency
            )
            let directionHint = columns.direction.flatMap { parseDirection(cell($0)) }
            let ref = cell(columns.reference)

            rawRows.append(RawRow(
                rowNumber: entry.rowNumber,
                date: date,
                description: description,
                details: details,
                signedAmount: signedAmount,
                debit: debitAmount,
                credit: creditAmount,
                directionHint: directionHint,
                currency: rowCurrency,
                typeLabel: typeText.isEmpty ? nil : typeText,
                reference: ref.isEmpty ? nil : ref
            ))
        }

        // Determine sign convention for single signed amount columns.
        let positiveIsDebit: Bool = {
            if columns.amountIsDebitHeader { return true }
            // Prefer explicit transaction type labels (e.g. Purchase vs Refund) over sign-count ratios.
            var positiveDebitVotes = 0
            var negativeDebitVotes = 0
            for row in rawRows {
                guard row.directionHint == nil, let value = row.signedAmount, value != 0,
                      let typeDir = row.typeLabel.flatMap(parseTypeDirection) else { continue }
                if (value > 0 && typeDir == .debit) || (value < 0 && typeDir == .credit) {
                    positiveDebitVotes += 1
                } else {
                    negativeDebitVotes += 1
                }
            }
            if positiveDebitVotes > 0 && negativeDebitVotes == 0 { return true }
            if negativeDebitVotes > 0 && positiveDebitVotes == 0 { return false }

            let signed = rawRows.compactMap { row -> (Decimal, String)? in
                guard row.directionHint == nil, let value = row.signedAmount else { return nil }
                return (value, row.description + " " + (row.details ?? "") + " " + (row.typeLabel ?? ""))
            }
            guard !signed.isEmpty else { return false }
            let positives = signed.filter { $0.0 > 0 }
            let negatives = signed.filter { $0.0 < 0 }
            if negatives.isEmpty && !positives.isEmpty { return true }
            // Credit card exports (e.g. Apple Card, Amex, Chase card) report charges as positive
            // and card payments/refunds as negative.
            if positives.count > negatives.count * 2 {
                let negativeLooksLikePaymentOrCredit = negatives.contains { _, text in
                    text.range(of: #"\b(?:payment|autopay|thank you|refund|credit|cashback|adjustment|rimborso|storno|remboursement|gutschrift)\b"#,
                               options: [.regularExpression, .caseInsensitive]) != nil
                }
                if negativeLooksLikePaymentOrCredit { return true }
            }
            return false
        }()

        var transactions: [Transaction] = []
        transactions.reserveCapacity(rawRows.count)

        for row in rawRows {
            let direction: Direction
            let amount: Decimal
            if let debit = row.debit, debit > 0 {
                direction = .debit
                amount = debit
            } else if let credit = row.credit, credit > 0 {
                direction = .credit
                amount = credit
            } else if let signed = row.signedAmount {
                if let hint = row.directionHint ?? row.typeLabel.flatMap(parseTypeDirection) {
                    direction = hint
                } else {
                    direction = positiveIsDebit ? (signed > 0 ? .debit : .credit) : (signed < 0 ? .debit : .credit)
                }
                amount = abs(signed)
            } else {
                continue
            }

            transactions.append(Transaction(
                rowNumber: row.rowNumber,
                date: row.date,
                rawDescription: row.description,
                rawDetails: row.details,
                amount: amount,
                currency: row.currency,
                direction: direction,
                typeLabel: row.typeLabel,
                reference: row.reference
            ))
        }

        return ParsedStatement(
            transactions: transactions,
            inferredCurrency: effectiveCurrency,
            skippedRows: skipped
        )
    }

    // MARK: - Delimiter & Header Detection

    struct Columns {
        let date: Int
        let description: Int
        let details: Int?
        let amount: Int?
        let amountIsDebitHeader: Bool
        let debit: Int?
        let credit: Int?
        let direction: Int?
        let currency: Int?
        let status: Int?
        let type: Int?
        let reference: Int?
    }

    private struct Layout {
        let delimiter: Character
        let rows: [(rowNumber: Int, fields: [String])]
        let headerIndex: Int
        let columns: Columns
        let headerCurrency: ExtractedCurrency?
        let preambleCurrency: ExtractedCurrency?

        var inferredCurrency: String? {
            StatementCSVParser.resolveCurrency([headerCurrency, preambleCurrency])
        }
    }

    private static let candidateDelimiters: [Character] = [",", ";", "\t"]

    private static func detectLayout(in text: String) -> Layout? {
        var best: (score: Int, layout: Layout)?
        for delimiter in candidateDelimiters {
            let rows = parseRows(text, delimiter: delimiter)
            guard rows.count >= 2 else { continue }
            let searchLimit = min(rows.count, 150)
            for idx in 0..<searchLimit {
                let fields = rows[idx].fields
                guard fields.count >= 3 else { continue }
                guard let (columns, headerScore, headerCurrency) = matchColumns(fields) else { continue }
                // Count how many of the next 10 rows have compatible column count.
                let sample = rows.dropFirst(idx + 1).prefix(10)
                let matchingWidth = sample.filter { abs($0.fields.count - fields.count) <= 1 }.count
                let totalScore = headerScore * 10 + matchingWidth * 5 + (fields.count >= 4 ? 2 : 0)
                if best == nil || totalScore > best!.score {
                    let preambleCurrency = inferPreambleCurrency(Array(rows.prefix(idx)))
                    let layout = Layout(
                        delimiter: delimiter,
                        rows: rows,
                        headerIndex: idx,
                        columns: columns,
                        headerCurrency: headerCurrency,
                        preambleCurrency: preambleCurrency
                    )
                    best = (totalScore, layout)
                }
            }
        }
        return best?.layout
    }

    private static let nameHeaders = Set(CSVField.name.aliases)
    private static let cycleHeaders = Set(CSVField.cycle.aliases)

    private static func matchColumns(_ rawHeaders: [String]) -> (Columns, Int, ExtractedCurrency?)? {
        let headers = rawHeaders.map(normalizedHeader)

        // The extra cycle aliases include "Period", which can also be bank
        // metadata. Require a subscription name column for those aliases.
        if headers.contains(where: { $0 == "billing cycle" || $0 == "cycle" || $0 == "cadence" || $0 == "billing period" })
            || (!nameHeaders.isDisjoint(with: headers) && !cycleHeaders.isDisjoint(with: headers)) {
            return nil
        }

        func firstMatch(_ exact: [String], contains: [String] = [], excluding: [String] = []) -> Int? {
            for candidate in exact {
                if let idx = headers.firstIndex(where: { $0 == candidate && !excluding.contains(where: $0.contains) }) {
                    return idx
                }
            }
            for candidate in contains {
                if let idx = headers.firstIndex(where: { $0.contains(candidate) && !excluding.contains(where: $0.contains) }) {
                    return idx
                }
            }
            return nil
        }

        // Date: prefer transaction/booking/started/completed date over value/post date when both exist.
        let dateCol = firstMatch(
            [
                "transaction date", "booking date", "started date", "completed date", "date", "data",
                "data operazione", "data contabile", "data movimento", "data transazione",
                "date operation", "date de l operation", "buchungstag", "buchungsdatum", "datum",
                "fecha", "fecha operacion", "fecha de operacion", "transactiedatum", "boekdatum", "data de movimento",
            ],
            contains: [
                "transaction date", "booking date", "started date", "completed date", "posting date",
                "value date", "data valuta", "valuta", "wertstellung", "fecha valor", "date", "data", "datum", "fecha",
            ],
            excluding: ["update", "birth", "expir", "due", "next", "created"]
        )

        // Primary merchant / payee / description column.
        let merchantExact = [
            "merchant", "merchant name", "payee", "counterparty", "beneficiary", "beneficiario",
            "partner name", "empfanger", "begunstigter", "auftraggeber", "controparte", "esercente",
            "commercant", "comercio", "naam / omschrijving", "naam", "name",
        ]
        let descExact = [
            "description", "descrizione", "descrizione operazione", "descrizione completa", "causale",
            "dettagli", "details", "narrative", "memo", "libelle", "libelle de l operation",
            "verwendungszweck", "buchungstext", "concepto", "omschrijving", "mededelingen",
            "descricao", "movimento", "operazione", "title", "item", "summary",
        ]

        let merchantCol = firstMatch(merchantExact, contains: ["merchant", "payee", "counterpart", "beneficiar", "empfanger", "esercent"])
        let descCol = firstMatch(descExact, contains: ["description", "descrizion", "causale", "narrative", "libelle", "verwendungszweck", "concepto", "omschrijving", "descricao", "dettagl", "detail", "memo"], excluding: ["account", "card"])

        let primaryDesc: Int?
        let secondaryDesc: Int?
        if let m = merchantCol, let d = descCol, m != d {
            primaryDesc = m
            secondaryDesc = d
        } else {
            primaryDesc = merchantCol ?? descCol
            secondaryDesc = nil
        }

        // Split debit / credit columns.
        let debitCol = firstMatch(
            ["debit", "debits", "outflow", "withdrawal", "withdrawals", "money out", "paid out", "spent", "addebiti", "addebito", "uscite", "uscita", "dare", "soll", "ausgaben", "cargo", "cargos", "af", "debito"],
            contains: ["debit", "outflow", "withdrawal", "money out", "paid out", "addebit", "uscit", "ausgab"],
            excluding: ["direct debit", "card", "credit", "indicator", "type", "money in/out", "money in /out", "money in out", "money out/in"]
        )
        let creditCol = firstMatch(
            ["credit", "credits", "inflow", "deposit", "deposits", "money in", "paid in", "accrediti", "accredito", "entrate", "entrata", "avere", "haben", "einnahmen", "abono", "abonos", "bij", "credito"],
            contains: ["credit", "inflow", "deposit", "money in", "paid in", "accredit", "entrat", "einnahm"],
            excluding: ["card", "debit", "indicator", "type", "money in/out", "money in /out", "money in out", "money out/in"]
        )

        // Single signed amount column.
        let amountCol = firstMatch(
            [
                "amount", "amount (eur)", "amount (usd)", "amount (gbp)", "importo", "importo eur",
                "montant", "betrag", "importe", "bedrag", "valor", "value", "total", "gross", "net",
                "transaction amount", "amount eur", "amount usd", "amount gbp",
                "money in/out", "money in /out", "money in / out", "money in out", "money out/in", "in/out",
            ],
            contains: ["amount", "importo", "montant", "betrag", "importe", "bedrag", "valor", "money in/out", "money in /out", "money in out", "money out/in"],
            excluding: ["balance", "saldo", "solde", "fee", "commission", "tax", "vat", "iva", "original", "foreign", "running", "total balance"]
        )

        // Direction indicator column (e.g. ING NL "Af Bij", "Debit/Credit", "CR/DR").
        let directionCol = firstMatch(
            ["af bij", "debit/credit", "credit/debit", "dr/cr", "cr/dr", "direction", "d/c", "c/d", "segno", "sign"],
            contains: ["af bij", "debit/credit", "credit/debit", "dr/cr"]
        )

        let currencyCol = firstMatch(
            ["currency", "ccy", "curr", "valuta", "divisa", "devise", "wahrung", "moneda", "moeda", "muntsoort"],
            contains: ["currency", "divisa", "devise", "wahrung", "moneda", "moeda"],
            excluding: ["date", "data", "rate", "exchange", "original", "foreign"]
        )

        let statusCol = firstMatch(
            ["state", "status", "stato", "statut", "estado"],
            contains: ["status", "state", "stato"],
            excluding: ["statement"]
        )

        let typeCol = firstMatch(
            ["type", "tipo", "transaction type", "tipo operazione", "tipo movimento", "movement type", "category", "categoria", "kategorie", "mutatiesoort"],
            contains: ["transaction type", "tipo operazione", "tipo movimento", "mutatiesoort"]
        )

        let referenceCol = firstMatch(
            ["reference", "id", "transaction id", "riferimento", "cro", "trn", "ref"],
            contains: ["transaction id", "reference", "riferimento"]
        )

        guard let date = dateCol, let desc = primaryDesc else { return nil }
        guard amountCol != nil || debitCol != nil else { return nil }
        // Guard against date == desc or date == amount collisions.
        if date == desc { return nil }
        if let a = amountCol, a == date || a == desc { return nil }
        if let d = debitCol, d == date || d == desc { return nil }

        let amountHeaderRaw = (amountCol ?? debitCol).map { rawHeaders[$0] } ?? ""
        let headerCurrency = extractCurrencyDetail(amountHeaderRaw)
        let amountHeaderNorm = normalizedHeader(amountHeaderRaw)
        let amountIsDebitHeader = debitCol != nil && amountCol == nil
            || ["debit", "outflow", "spent", "charge", "addebit", "uscit"].contains(where: amountHeaderNorm.contains)

        var score = 3 // date + desc + amount/debit
        if secondaryDesc != nil { score += 1 }
        if currencyCol != nil { score += 1 }
        if creditCol != nil { score += 1 }
        if statusCol != nil { score += 1 }
        if typeCol != nil { score += 1 }

        let columns = Columns(
            date: date,
            description: desc,
            details: secondaryDesc,
            amount: amountCol,
            amountIsDebitHeader: amountIsDebitHeader,
            debit: debitCol,
            credit: creditCol,
            direction: directionCol,
            currency: currencyCol,
            status: statusCol,
            type: typeCol,
            reference: referenceCol
        )
        return (columns, score, headerCurrency)
    }

    private static func inferPreambleCurrency(_ preambleRows: [(rowNumber: Int, fields: [String])]) -> ExtractedCurrency? {
        for row in preambleRows {
            let line = row.fields.joined(separator: " ")
            if line.range(of: #"\b(?:currency|divisa|valuta|devise|w[aä]hrung|moneda|moeda|eur|usd|gbp|chf)\b"#,
                          options: [.regularExpression, .caseInsensitive]) != nil,
               let detail = extractCurrencyDetail(line) {
                return detail
            }
        }
        return nil
    }

    // MARK: - RFC 4180 Row Parser (Arbitrary Delimiter)

    static func parseRows(_ text: String, delimiter: Character) -> [(rowNumber: Int, fields: [String])] {
        var result: [(Int, [String])] = []
        var row: [String] = []
        var field = ""
        var insideQuotes = false
        var wasQuoted = false
        var lineNumber = 1
        var rowStartLine = 1

        var cursor = text.hasPrefix("\u{FEFF}") ? text.index(after: text.startIndex) : text.startIndex

        func endField() {
            row.append(wasQuoted ? field : field.trimmingCharacters(in: .whitespaces))
            field = ""
            wasQuoted = false
        }

        func endRow() {
            endField()
            if !(row.count == 1 && row[0].isEmpty) {
                result.append((rowStartLine, row))
            }
            row = []
            rowStartLine = lineNumber
        }

        while cursor < text.endIndex {
            let ch = text[cursor]
            text.formIndex(after: &cursor)

            if insideQuotes {
                if ch == "\"" {
                    if cursor < text.endIndex && text[cursor] == "\"" {
                        field.append("\"")
                        text.formIndex(after: &cursor)
                    } else {
                        insideQuotes = false
                    }
                } else if ch == "\n" || ch == "\r" || ch == "\r\n" {
                    field.append("\n")
                    lineNumber += 1
                } else {
                    field.append(ch)
                }
                continue
            }

            if ch == "\"" && field.isEmpty && !wasQuoted {
                insideQuotes = true
                wasQuoted = true
            } else if ch == delimiter {
                endField()
            } else if ch == "\n" || ch == "\r" || ch == "\r\n" {
                lineNumber += 1
                endRow()
            } else {
                field.append(ch)
            }
        }

        if !field.isEmpty || !row.isEmpty || wasQuoted {
            endRow()
        }
        return result
    }

    // MARK: - Date Parsing & Column Disambiguation

    private enum DateOrder { case dmy, mdy }

    private static func inferDateOrder(
        rows: [(rowNumber: Int, fields: [String])],
        dateColumn: Int,
        delimiter: Character,
        currencyHint: String?
    ) -> DateOrder {
        var firstOver12 = 0
        var secondOver12 = 0
        var dotCount = 0
        var numericPairs: [(Int, Int, Int)] = []

        for entry in rows.prefix(500) {
            guard entry.fields.indices.contains(dateColumn) else { continue }
            let token = datePrefix(entry.fields[dateColumn])
            if let (a, b, y, sep) = splitNumericDate(token), y >= 1000 || token.count <= 10 {
                if sep == "." { dotCount += 1 }
                if a > 12 && a <= 31 { firstOver12 += 1 }
                if b > 12 && b <= 31 { secondOver12 += 1 }
                if numericPairs.count < 100 { numericPairs.append((a, b, y)) }
            }
        }

        if firstOver12 > 0 && secondOver12 == 0 { return .dmy }
        if secondOver12 > 0 && firstOver12 == 0 { return .mdy }
        if dotCount > 0 { return .dmy }

        // If every date has both components <= 12, only let sequence order settle DMY vs MDY
        // when one interpretation is strictly monotonic (ascending or descending) and the other
        // reverses direction. When both are monotonic (e.g. monthly 01/05, 02/05, 03/05),
        // dates alone cannot settle it, so fall through to format and currency hints.
        if numericPairs.count >= 3 {
            func isMonotonic(_ order: DateOrder) -> Bool {
                var dates: [Date] = []
                dates.reserveCapacity(numericPairs.count)
                for (a, b, y) in numericPairs {
                    let year = normalizeYear(y)
                    let month = order == .dmy ? b : a
                    let day = order == .dmy ? a : b
                    guard let d = makeDate(year: year, month: month, day: day) else { return false }
                    dates.append(d)
                }
                guard dates.count >= 3, dates.first != dates.last else { return false }
                let ascending = zip(dates, dates.dropFirst()).allSatisfy { $0.0 <= $0.1 }
                let descending = zip(dates, dates.dropFirst()).allSatisfy { $0.0 >= $0.1 }
                return ascending || descending
            }
            let dmyMonotonic = isMonotonic(.dmy)
            let mdyMonotonic = isMonotonic(.mdy)
            if dmyMonotonic != mdyMonotonic { return dmyMonotonic ? .dmy : .mdy }
        }

        if delimiter == ";" { return .dmy }
        if let c = currencyHint, ["EUR", "GBP", "CHF", "SEK", "NOK", "DKK", "PLN"].contains(c) { return .dmy }
        if currencyHint == "USD" { return .mdy }
        return .dmy
    }

    private static func datePrefix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip ISO/SQL timestamps like "2026-09-17T14:22:01Z" or "17/09/2026 14:22:01".
        if let tIdx = trimmed.firstIndex(of: "T"),
           trimmed[..<tIdx].range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
            return String(trimmed[..<tIdx])
        }
        if let space = trimmed.firstIndex(of: " ") {
            let head = String(trimmed[..<space])
            let tail = String(trimmed[trimmed.index(after: space)...])
            if tail.range(of: #"^\d{1,2}:\d{2}"#, options: .regularExpression) != nil {
                return head
            }
        }
        return trimmed
    }

    private static func splitNumericDate(_ token: String) -> (Int, Int, Int, Character)? {
        for sep: Character in ["/", ".", "-"] {
            let parts = token.split(separator: sep, omittingEmptySubsequences: false)
            guard parts.count == 3,
                  let p0 = Int(parts[0]), let p1 = Int(parts[1]), let p2 = Int(parts[2]) else { continue }
            // Skip ISO YYYY-MM-DD (handled separately as unambiguous YMD).
            if parts[0].count == 4 { return nil }
            if parts[2].count == 4 || parts[2].count == 2 {
                return (p0, p1, p2, sep)
            }
        }
        return nil
    }

    private static func parseDate(_ raw: String, order: DateOrder) -> Date? {
        let token = datePrefix(raw)
        guard !token.isEmpty else { return nil }

        // 1. Unambiguous ISO / YMD: YYYY-MM-DD, YYYY/MM/DD, YYYY.MM.DD
        for sep: Character in ["-", "/", "."] {
            let parts = token.split(separator: sep, omittingEmptySubsequences: false)
            if parts.count == 3, parts[0].count == 4,
               let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) {
                return makeDate(year: y, month: m, day: d)
            }
        }

        // 2. Compact YYYYMMDD (some German/Dutch bank CSVs like ING)
        if token.count == 8, token.allSatisfy(\.isNumber),
           let y = Int(token.prefix(4)), let m = Int(token.dropFirst(4).prefix(2)), let d = Int(token.suffix(2)) {
            return makeDate(year: y, month: m, day: d)
        }

        // 3. Numeric DMY or MDY
        if let (a, b, y, _) = splitNumericDate(token) {
            let year = normalizeYear(y)
            let (day, month) = order == .dmy ? (a, b) : (b, a)
            return makeDate(year: year, month: month, day: day)
        }

        // 4. Named months (EN/IT/FR/DE/ES/NL/PT): "17 Sep 2026", "Sep 17, 2026", "17-set-2026"
        return parseNamedMonthDate(token)
    }

    /// Multilingual month lookup shared by CSV, PDF statement, billing-history, and subscription-list parsers.
    static let monthLookup: [String: Int] = [
        "jan": 1, "january": 1, "gen": 1, "gennaio": 1, "janv": 1, "janvier": 1, "januar": 1, "ene": 1, "enero": 1, "januari": 1, "janeiro": 1,
        "feb": 2, "february": 2, "febbraio": 2, "fev": 2, "fevr": 2, "fevrier": 2, "februar": 2, "febrero": 2, "februari": 2, "fevereiro": 2,
        "mar": 3, "march": 3, "marzo": 3, "mars": 3, "marz": 3, "mrt": 3, "maart": 3, "marco": 3,
        "apr": 4, "april": 4, "aprile": 4, "avr": 4, "avril": 4, "abr": 4, "abril": 4,
        "may": 5, "mag": 5, "maggio": 5, "mai": 5, "mayo": 5, "mei": 5, "maio": 5,
        "jun": 6, "june": 6, "giu": 6, "giugno": 6, "juin": 6, "juni": 6, "junio": 6, "junho": 6,
        "jul": 7, "july": 7, "lug": 7, "luglio": 7, "juil": 7, "juillet": 7, "juli": 7, "julio": 7, "julho": 7,
        "aug": 8, "august": 8, "ago": 8, "agosto": 8, "aout": 8, "augustus": 8,
        "sep": 9, "sept": 9, "september": 9, "set": 9, "settembre": 9, "septembre": 9, "septiembre": 9, "setembro": 9,
        "oct": 10, "october": 10, "ott": 10, "ottobre": 10, "octobre": 10, "okt": 10, "oktober": 10, "octubre": 10, "out": 10, "outubro": 10,
        "nov": 11, "november": 11, "novembre": 11, "noviembre": 11, "novembro": 11,
        "dec": 12, "december": 12, "dic": 12, "dicembre": 12, "decembre": 12, "dez": 12, "dezember": 12, "diciembre": 12, "dezembro": 12,
    ]

    private static func parseNamedMonthDate(_ token: String) -> Date? {
        let folded = token
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "/", with: " ")
        let parts = folded.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 3 else { return nil }
        // "17 sep 2026"
        if let day = Int(parts[0]), let month = monthLookup[parts[1]], let year = Int(parts[2]) {
            return makeDate(year: normalizeYear(year), month: month, day: day)
        }
        // "sep 17 2026"
        if let month = monthLookup[parts[0]], let day = Int(parts[1]), let year = Int(parts[2]) {
            return makeDate(year: normalizeYear(year), month: month, day: day)
        }
        return nil
    }

    private static func normalizeYear(_ year: Int) -> Int {
        guard year < 100 else { return year }
        return year >= 70 ? 1900 + year : 2000 + year
    }

    static func makeDate(year: Int, month: Int, day: Int) -> Date? {
        guard (1990...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        let comps = DateComponents(calendar: gmtCalendar, timeZone: .gmt, year: year, month: month, day: day)
        guard let date = comps.date else { return nil }
        // Reject rolled-over dates such as 31 Feb.
        let check = gmtCalendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year && check.month == month && check.day == day else { return nil }
        return date
    }

    // MARK: - Money & Currency Parsing

    static func parseMoney(_ raw: String, delimiter: Character = ",") -> (value: Decimal, currency: String?)? {
        guard let detailed = parseMoneyDetailed(raw, delimiter: delimiter) else { return nil }
        return (detailed.value, detailed.currency?.defaultCode)
    }

    private static func parseMoneyDetailed(_ raw: String, delimiter: Character = ",") -> (value: Decimal, currency: ExtractedCurrency?)? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let currency = extractCurrencyDetail(text, allowLowercaseCode: true)
        var negative = false

        // Accounting parentheses: "(12.99)" or "(€12,99)"
        if text.hasPrefix("(") && text.hasSuffix(")") {
            negative = true
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        // Normalize Unicode minus/en-dash.
        text = text.replacingOccurrences(of: "\u{2212}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .replacingOccurrences(of: "\u{00A0}", with: " ")

        if text.hasPrefix("-") {
            negative = true
            text.removeFirst()
        } else if text.hasSuffix("-") {
            negative = true
            text.removeLast()
        } else if text.hasPrefix("+") {
            text.removeFirst()
        }

        // Remove currency symbols and alphabetic codes, keeping digits, separators, signs.
        var cleaned = ""
        for ch in text {
            if ch == "-" && cleaned.isEmpty {
                negative = true
            } else if ch.isNumber || ch == "." || ch == "," || ch == "'" || ch == " " {
                cleaned.append(ch)
            }
        }
        cleaned = cleaned.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "'", with: "")
        guard !cleaned.isEmpty, cleaned.contains(where: \.isNumber) else { return nil }

        let normalizedNumber: String
        let hasComma = cleaned.contains(",")
        let hasDot = cleaned.contains(".")

        if hasComma && hasDot {
            let lastComma = cleaned.lastIndex(of: ",")!
            let lastDot = cleaned.lastIndex(of: ".")!
            if lastComma > lastDot {
                // European: "1.234,56"
                normalizedNumber = cleaned.replacingOccurrences(of: ".", with: "")
                    .replacingOccurrences(of: ",", with: ".")
            } else {
                // US/UK: "1,234.56"
                normalizedNumber = cleaned.replacingOccurrences(of: ",", with: "")
            }
        } else if hasComma {
            let parts = cleaned.split(separator: ",", omittingEmptySubsequences: false)
            if parts.count == 2 && (parts[1].count == 1 || parts[1].count == 2) {
                normalizedNumber = cleaned.replacingOccurrences(of: ",", with: ".")
            } else if parts.count == 2 && parts[1].count == 3 && parts[0] == "0" {
                normalizedNumber = cleaned.replacingOccurrences(of: ",", with: ".")
            } else {
                normalizedNumber = cleaned.replacingOccurrences(of: ",", with: "")
            }
        } else if hasDot {
            let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count > 2 {
                // Multiple dots: thousands separators ("1.234.567")
                normalizedNumber = cleaned.replacingOccurrences(of: ".", with: "")
            } else if parts.count == 2 && parts[1].count == 3 && delimiter == ";" && parts[0] != "0" {
                // Semicolon-delimited EU export without decimals ("1.200")
                normalizedNumber = cleaned.replacingOccurrences(of: ".", with: "")
            } else {
                normalizedNumber = cleaned
            }
        } else {
            normalizedNumber = cleaned
        }

        guard let value = Decimal(string: normalizedNumber, locale: Locale(identifier: "en_US_POSIX")),
              !value.isNaN else { return nil }
        return (negative ? -value : value, currency)
    }

    private enum ExtractedCurrency {
        case explicit(String)
        case ambiguousDollar
        case ambiguousYen

        var defaultCode: String {
            switch self {
            case .explicit(let code): code
            case .ambiguousDollar: "USD"
            case .ambiguousYen: "JPY"
            }
        }
    }

    private static let dollarCurrencies: Set<String> = [
        "USD", "CAD", "AUD", "NZD", "HKD", "SGD", "TWD", "MXN", "ARS", "CLP", "COP",
        "DOP", "JMD", "TTD", "BND", "BBD", "BMD", "BSD", "BZD", "FJD", "GYD", "KYD",
        "LRD", "NAD", "SBD", "SRD", "XCD", "BRL", "UYU",
    ]
    private static let yenCurrencies: Set<String> = ["JPY", "CNY"]

    /// Resolves currency from ordered candidate sources (most specific first:
    /// Currency column, amount cell, column header, preamble).
    /// Ambiguous bare `$` / `¥` defers to any explicit ISO code in a compatible currency family
    /// before falling back to USD / JPY.
    private static func resolveCurrency(
        _ candidates: [ExtractedCurrency?],
        fallback: String? = nil
    ) -> String? {
        let present = candidates.compactMap { $0 }
        guard !present.isEmpty else { return fallback }

        let firstExplicit: String? = present.compactMap {
            if case .explicit(let code) = $0 { return code }
            return nil
        }.first

        switch present[0] {
        case .explicit(let code):
            return code
        case .ambiguousDollar:
            if let explicit = firstExplicit, dollarCurrencies.contains(explicit) {
                return explicit
            }
            return "USD"
        case .ambiguousYen:
            if let explicit = firstExplicit, yenCurrencies.contains(explicit) {
                return explicit
            }
            return "JPY"
        }
    }

    private static let knownCurrencies: Set<String> = Set(
        Locale.Currency.isoCurrencies.map { $0.identifier.uppercased() }
    )

    private static let qualifiedDollarRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])(USD|US|CAD|CA|C|AUD|AU|A|NZD|NZ|HKD|HK|SGD|SG|S|TWD|NT|TW|MXN|MX|R|AR|CL|CO)\$"#,
        options: .caseInsensitive
    )

    private static let qualifiedYenRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])(CNY|CN|RMB|JPY|JP)¥"#,
        options: .caseInsensitive
    )

    private static let qualifiedDollarMap: [String: String] = [
        "US": "USD", "USD": "USD",
        "CA": "CAD", "CAD": "CAD", "C": "CAD",
        "AU": "AUD", "AUD": "AUD", "A": "AUD",
        "NZ": "NZD", "NZD": "NZD",
        "HK": "HKD", "HKD": "HKD",
        "SG": "SGD", "SGD": "SGD", "S": "SGD",
        "NT": "TWD", "TW": "TWD", "TWD": "TWD",
        "MX": "MXN", "MXN": "MXN",
        "R": "BRL",
        "AR": "ARS",
        "CL": "CLP",
        "CO": "COP",
    ]

    /// Maps a single currency symbol or ISO 4217 code token (`"€"`, `"US$"`, `"CA$"`, `"TWD"`, etc.) to its uppercase ISO code.
    static func mapCurrencySymbolOrCode(_ raw: String) -> String? {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch upper {
        case "€", "EUR": return "EUR"
        case "$", "US$", "USD$", "USD": return "USD"
        case "£", "GBP": return "GBP"
        case "¥", "JP¥", "JPY¥", "JPY": return "JPY"
        case "CN¥", "CNY¥", "RMB¥", "CNY": return "CNY"
        case "₹", "INR": return "INR"
        case "₩", "KRW": return "KRW"
        case "₪", "ILS": return "ILS"
        case "฿", "THB": return "THB"
        case "₺", "TRY": return "TRY"
        case "CA$", "CAD$", "C$", "CAD": return "CAD"
        case "AU$", "AUD$", "A$", "AUD": return "AUD"
        case "NZ$", "NZD$", "NZD": return "NZD"
        case "HK$", "HKD$", "HKD": return "HKD"
        case "SG$", "SGD$", "S$", "SGD": return "SGD"
        case "NT$", "TW$", "TWD$", "TWD": return "TWD"
        case "MX$", "MXN$", "MXN": return "MXN"
        case "R$", "BRL": return "BRL"
        case "ZŁ", "PLN": return "PLN"
        default: return knownCurrencies.contains(upper) ? upper : nil
        }
    }

    static func normalizeCurrency(_ raw: String) -> String? {
        normalizeCurrencyDetail(raw)?.defaultCode
    }

    private static func normalizeCurrencyDetail(_ raw: String) -> ExtractedCurrency? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        if knownCurrencies.contains(upper) { return .explicit(upper) }
        return extractCurrencyDetail(trimmed, allowLowercaseCode: true)
    }

    private static func extractCurrencyFromText(_ text: String, allowLowercaseCode: Bool = false) -> String? {
        extractCurrencyDetail(text, allowLowercaseCode: allowLowercaseCode)?.defaultCode
    }

    private static func extractCurrencyDetail(_ text: String, allowLowercaseCode: Bool = false) -> ExtractedCurrency? {
        // 1. Explicit 3-letter ISO 4217 codes always take precedence over ambiguous symbols
        //    (e.g. "-¥12.99 CNY" -> CNY, "-$12.99 CAD" -> CAD, "99 TWD" -> TWD).
        //    Require uppercase tokens in free-text headers/preambles to avoid English words like "All" or "Top".
        let rawTokens = text.split { !$0.isLetter }.map(String.init)
        for token in rawTokens where token.count == 3 {
            let upper = token.uppercased()
            guard allowLowercaseCode || token == upper else { continue }
            if knownCurrencies.contains(upper) {
                return .explicit(upper)
            }
        }
        // 2. Unambiguous single-currency symbols.
        if text.contains("€") { return .explicit("EUR") }
        if text.contains("£") { return .explicit("GBP") }
        if text.contains("₹") { return .explicit("INR") }
        if text.contains("₩") { return .explicit("KRW") }
        if text.contains("₪") { return .explicit("ILS") }
        if text.contains("฿") { return .explicit("THB") }
        if text.contains("₺") { return .explicit("TRY") }
        if text.contains("zł") || text.contains("ZŁ") { return .explicit("PLN") }
        // 3. Qualified dollar/yen symbols (CA$, A$, NZ$, HK$, S$, NT$, R$, US$, CN¥, JP¥) before bare "$" / "¥".
        if text.contains("$") {
            let ns = text as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let match = qualifiedDollarRegex.firstMatch(in: text, range: range),
               match.range(at: 1).location != NSNotFound {
                let prefix = ns.substring(with: match.range(at: 1)).uppercased()
                if let mapped = qualifiedDollarMap[prefix] { return .explicit(mapped) }
            }
            return .ambiguousDollar
        }
        if text.contains("¥") {
            let ns = text as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let match = qualifiedYenRegex.firstMatch(in: text, range: range),
               match.range(at: 1).location != NSNotFound {
                let prefix = ns.substring(with: match.range(at: 1)).uppercased()
                return .explicit(prefix.hasPrefix("JP") ? "JPY" : "CNY")
            }
            return .ambiguousYen
        }
        return nil
    }

    // MARK: - Direction, Status & Noise Filtering

    private static let instrumentPrefixRegex = try! NSRegularExpression(
        pattern: #"\b(?:credit|debit|charge|prepaid|bank)\s+card\b"#,
        options: .caseInsensitive
    )

    private static let explicitCreditTypeRegex = try! NSRegularExpression(
        pattern: #"(?:\b(?:refund|return|reversal|rebate|chargeback|rimborso|storno|remboursement|gutschrift|abono|devolucion|accredito)\b|^(?:(?:merchant|card|statement|account)\s+)?credit$)"#,
        options: .caseInsensitive
    )

    private static let explicitDebitTypeRegex = try! NSRegularExpression(
        pattern: #"(?:\b(?:purchase|sale|charge|debit|acquisto|addebito|compra|achat|lastschrift|einkauf|cargo)\b|^pos$)"#,
        options: .caseInsensitive
    )

    private static func parseTypeDirection(_ raw: String) -> Direction? {
        let norm = normalizedHeader(raw)
        guard !norm.isEmpty else { return nil }
        // Strip payment-instrument nouns ("Credit Card", "Debit Card") so they stay neutral on their own
        // and never override compound labels like "Credit Card Purchase" or "Debit Card Refund".
        let nsNorm = norm as NSString
        let stripped = instrumentPrefixRegex.stringByReplacingMatches(
            in: norm,
            range: NSRange(location: 0, length: nsNorm.length),
            withTemplate: " "
        )
        .split(whereSeparator: \.isWhitespace)
        .joined(separator: " ")
        guard !stripped.isEmpty else { return nil }

        let nsStripped = stripped as NSString
        let range = NSRange(location: 0, length: nsStripped.length)
        if explicitCreditTypeRegex.firstMatch(in: stripped, range: range) != nil {
            return .credit
        }
        if explicitDebitTypeRegex.firstMatch(in: stripped, range: range) != nil {
            return .debit
        }
        return nil
    }

    private static func parseDirection(_ raw: String) -> Direction? {
        let norm = normalizedHeader(raw)
        switch norm {
        case "debit", "dr", "d", "af", "out", "outflow", "uscita", "uscite", "addebito", "soll", "cargo":
            return .debit
        case "credit", "cr", "c", "bij", "in", "inflow", "entrata", "entrate", "accredito", "haben", "abono":
            return .credit
        default:
            return nil
        }
    }

    private static func isSkippedStatus(_ norm: String) -> Bool {
        let skipped = [
            "pending", "reverted", "reversed", "declined", "failed", "cancelled", "canceled",
            "void", "expired", "rejected", "annullato", "annullata", "rifiutato", "stornato",
            "in sospeso", "in attesa", "en attente", "annule", "refuse", "abgelehnt", "storniert",
        ]
        return skipped.contains(where: { norm == $0 || norm.contains($0) })
    }

    private static let noisePattern = #"(?i)(?:^\s*(?:transfer\s+(?:to|from)|payment\s+(?:to|from)|sent\s+to|received\s+from|money\s+(?:sent|received)|to\s+pocket|from\s+pocket|bonifico\s+(?:a|da|disposto|ricevuto)|virement\s+(?:vers|de|re[cç]u)|[uü]berweisung\s+(?:an|von)|overboeking|transferencia\s+(?:a|de))\b|\b(?:atm withdrawal|cash withdrawal|prelievo(?:\s+bancomat|\s+atm)?|bancomat\s+prelievo|bargeldauszahlung|retrait\s+dab|top[\s-]?up|card\s+top[\s-]?up|ricarica\s+carta|currency\s+exchange|cambio\s+valuta|giroconto|internal\s+transfer|trasferimento\s+interno|to\s+pocket|from\s+pocket|pocket\s+withdrawal|vault\s+transfer|savings\s+vault|spare\s+change|round[\s-]?up|revpoints|salary|stipendio|payroll|interest\s+(?:paid|earned)|interessi\s+(?:attivi|creditori)|autopay\s+payment|payment\s+thank\s+you|credit\s+card\s+payment|saldo\s+iniziale|saldo\s+finale|opening\s+balance|closing\s+balance)\b)"#

    private static let noiseTypes: Set<String> = [
        "topup", "top-up", "top up", "exchange", "atm", "transfer", "vault", "pocket", "savings",
        "interest", "fee", "cashback", "reward", "revpoints",
    ]

    private static func isInternalOrNoiseMovement(description: String, details: String?, typeLabel: String) -> Bool {
        let normType = normalizedHeader(typeLabel)
        if !normType.isEmpty && noiseTypes.contains(normType) { return true }
        let combined = details.map { "\(description) \($0)" } ?? description
        return combined.range(of: noisePattern, options: .regularExpression) != nil
    }

    private static func normalizedHeader(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
